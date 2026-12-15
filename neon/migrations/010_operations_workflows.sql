-- QA only; requires coordinated gateway and APK.
-- statement
CREATE SCHEMA kkmp_ops;

-- statement
REVOKE ALL ON SCHEMA kkmp_ops FROM PUBLIC,anon,authenticated,kkmp_authenticated_permissions;

-- statement
CREATE TABLE kkmp_ops.requests(actor_id uuid NOT NULL,request_id uuid NOT NULL,action text NOT NULL,payload jsonb NOT NULL,result_id uuid NOT NULL,created_at timestamptz NOT NULL DEFAULT now(),PRIMARY KEY(actor_id,request_id,action));

-- statement
CREATE TABLE kkmp_ops.stocktake_baselines(item_id uuid PRIMARY KEY REFERENCES public.stocktake_items(id),inventory_id uuid NOT NULL,available integer NOT NULL,reserved integer NOT NULL);

-- statement
ALTER TABLE kkmp_ops.requests ENABLE ROW LEVEL SECURITY;

-- statement
ALTER TABLE kkmp_ops.stocktake_baselines ENABLE ROW LEVEL SECURITY;

-- statement
REVOKE ALL ON ALL TABLES IN SCHEMA kkmp_ops FROM PUBLIC,anon,authenticated,kkmp_authenticated_permissions;

-- statement
CREATE FUNCTION kkmp_ops.retry(p_request uuid,p_action text,p_payload jsonb) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$ DECLARE r kkmp_ops.requests%rowtype;BEGIN IF auth.uid() IS NULL OR auth.role() IS DISTINCT FROM 'authenticated' OR p_request IS NULL THEN RAISE EXCEPTION 'Request required';END IF;PERFORM pg_advisory_xact_lock(hashtextextended(auth.uid()::text||':'||p_request::text||':'||p_action,0));SELECT * INTO r FROM kkmp_ops.requests WHERE actor_id=auth.uid() AND request_id=p_request AND action=p_action;IF r.result_id IS NOT NULL AND r.payload IS DISTINCT FROM p_payload THEN RAISE EXCEPTION 'Conflicting request replay';END IF;RETURN r.result_id;END $$;

-- statement
CREATE FUNCTION kkmp_ops.remember(p_request uuid,p_action text,p_payload jsonb,p_result uuid) RETURNS void LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog,public AS $$ INSERT INTO kkmp_ops.requests(actor_id,request_id,action,payload,result_id) VALUES(auth.uid(),p_request,p_action,p_payload,p_result) $$;

-- statement
CREATE FUNCTION public.kkmp_po_create_v1(p_store_id uuid,p_request_id uuid,p_supplier_id uuid,p_notes text DEFAULT NULL,p_expected_at timestamptz DEFAULT NULL) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$ DECLARE rid uuid;payload jsonb;BEGIN PERFORM kkmp_pos.require_staff(p_store_id);payload:=jsonb_build_object('store',p_store_id,'supplier',p_supplier_id,'notes',left(p_notes,500),'expected',p_expected_at);rid:=kkmp_ops.retry(p_request_id,'po_create',payload);IF rid IS NOT NULL THEN RETURN rid;END IF;IF p_supplier_id IS NOT NULL AND NOT EXISTS(SELECT 1 FROM public.suppliers WHERE id=p_supplier_id AND store_id=p_store_id AND is_active) THEN RAISE EXCEPTION 'Supplier invalid';END IF;INSERT INTO public.purchase_orders(store_id,supplier_id,po_number,status,expected_at,notes,created_by) VALUES(p_store_id,p_supplier_id,'PO-'||upper(replace(p_request_id::text,'-','')),'draft',p_expected_at,left(p_notes,500),auth.uid()) RETURNING id INTO rid;PERFORM kkmp_ops.remember(p_request_id,'po_create',payload,rid);RETURN rid;END $$;

-- statement
CREATE FUNCTION public.kkmp_po_add_item_v1(p_purchase_order_id uuid,p_request_id uuid,p_product_id uuid,p_variant_id uuid,p_quantity integer,p_unit_cost numeric) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$ DECLARE po public.purchase_orders%rowtype;rid uuid;payload jsonb;BEGIN SELECT * INTO po FROM public.purchase_orders WHERE id=p_purchase_order_id FOR UPDATE;IF po.id IS NULL THEN RAISE EXCEPTION 'PO not found';END IF;PERFORM kkmp_pos.require_staff(po.store_id);payload:=jsonb_build_object('po',po.id,'product',p_product_id,'variant',p_variant_id,'quantity',p_quantity,'cost',p_unit_cost);rid:=kkmp_ops.retry(p_request_id,'po_item',payload);IF rid IS NOT NULL THEN RETURN rid;END IF;IF po.status<>'draft' OR p_quantity IS NULL OR p_quantity<1 OR p_quantity>100000 OR p_unit_cost IS NULL OR p_unit_cost<0 OR p_unit_cost>1000000000 OR p_unit_cost<>round(p_unit_cost,2) THEN RAISE EXCEPTION 'Invalid draft item';END IF;rid:=public.add_purchase_order_item(po.id,p_product_id,p_variant_id,p_quantity,p_unit_cost);PERFORM kkmp_ops.remember(p_request_id,'po_item',payload,rid);RETURN rid;END $$;

-- statement
CREATE FUNCTION public.kkmp_po_order_v1(p_purchase_order_id uuid) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$ DECLARE po public.purchase_orders%rowtype;BEGIN SELECT * INTO po FROM public.purchase_orders WHERE id=p_purchase_order_id FOR UPDATE;IF po.id IS NULL THEN RAISE EXCEPTION 'PO not found';END IF;PERFORM kkmp_pos.require_staff(po.store_id);IF po.status='ordered' THEN RETURN;END IF;IF po.status<>'draft' OR NOT EXISTS(SELECT 1 FROM public.purchase_order_items WHERE purchase_order_id=po.id) THEN RAISE EXCEPTION 'PO must contain items';END IF;UPDATE public.purchase_orders SET status='ordered',updated_at=now() WHERE id=po.id;INSERT INTO public.audit_logs(store_id,actor_id,action,entity_type,entity_id) VALUES(po.store_id,auth.uid(),'po_ordered','purchase_order',po.id::text);END $$;

-- statement
CREATE FUNCTION public.kkmp_po_receive_v2(p_purchase_order_id uuid,p_request_id uuid,p_receipts jsonb) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$ DECLARE po public.purchase_orders%rowtype;rid uuid;payload jsonb;BEGIN SELECT * INTO po FROM public.purchase_orders WHERE id=p_purchase_order_id FOR UPDATE;IF po.id IS NULL THEN RAISE EXCEPTION 'PO not found';END IF;PERFORM kkmp_pos.require_staff(po.store_id);payload:=jsonb_build_object('po',po.id,'receipts',p_receipts);rid:=kkmp_ops.retry(p_request_id,'po_receive',payload);IF rid IS NOT NULL THEN RETURN rid;END IF;IF po.status NOT IN ('ordered','partial') OR jsonb_typeof(p_receipts) IS DISTINCT FROM 'array' THEN RAISE EXCEPTION 'PO not ready';END IF;IF jsonb_array_length(p_receipts)<1 OR jsonb_array_length(p_receipts)>100 OR (SELECT count(DISTINCT v->>'item_id') FROM jsonb_array_elements(p_receipts)v)<>jsonb_array_length(p_receipts) THEN RAISE EXCEPTION 'Invalid receipts';END IF;PERFORM public.receive_purchase_order(po.id,p_receipts);PERFORM kkmp_ops.remember(p_request_id,'po_receive',payload,po.id);RETURN po.id;END $$;

-- statement
CREATE FUNCTION public.kkmp_stocktake_create_v2(p_store_id uuid,p_request_id uuid,p_notes text DEFAULT NULL) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$ DECLARE rid uuid;item uuid;x record;payload jsonb;BEGIN PERFORM kkmp_pos.require_staff(p_store_id);payload:=jsonb_build_object('store',p_store_id,'notes',left(p_notes,500));rid:=kkmp_ops.retry(p_request_id,'stocktake_create',payload);IF rid IS NOT NULL THEN RETURN rid;END IF;PERFORM pg_advisory_xact_lock(hashtextextended('stocktake:'||p_store_id::text,0));IF EXISTS(SELECT 1 FROM public.stocktakes WHERE store_id=p_store_id AND status='counting') THEN RAISE EXCEPTION 'A stocktake is already active';END IF;INSERT INTO public.stocktakes(store_id,status,notes,created_by) VALUES(p_store_id,'counting',left(p_notes,500),auth.uid()) RETURNING id INTO rid;FOR x IN SELECT i.id,i.product_id,i.variant_id,i.available_qty,i.reserved_qty FROM public.inventory i JOIN public.products p ON p.id=i.product_id WHERE p.store_id=p_store_id ORDER BY i.id FOR UPDATE OF i LOOP INSERT INTO public.stocktake_items(stocktake_id,product_id,variant_id,system_qty) VALUES(rid,x.product_id,x.variant_id,x.available_qty+x.reserved_qty) RETURNING id INTO item;INSERT INTO kkmp_ops.stocktake_baselines(item_id,inventory_id,available,reserved) VALUES(item,x.id,x.available_qty,x.reserved_qty);END LOOP;IF NOT FOUND THEN RAISE EXCEPTION 'No inventory for stocktake';END IF;PERFORM kkmp_ops.remember(p_request_id,'stocktake_create',payload,rid);RETURN rid;END $$;

-- statement
CREATE FUNCTION public.kkmp_stocktake_count_v2(p_item_id uuid,p_counted_qty integer) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$ DECLARE st public.stocktakes%rowtype;sid uuid;BEGIN SELECT stocktake_id INTO sid FROM public.stocktake_items WHERE id=p_item_id;SELECT * INTO st FROM public.stocktakes WHERE id=sid FOR UPDATE;IF st.id IS NULL THEN RAISE EXCEPTION 'Stocktake not found';END IF;PERFORM kkmp_pos.require_staff(st.store_id);IF st.status<>'counting' OR NOT EXISTS(SELECT 1 FROM kkmp_ops.stocktake_baselines WHERE item_id=p_item_id) OR p_counted_qty IS NULL OR p_counted_qty<0 OR p_counted_qty>100000000 THEN RAISE EXCEPTION 'Invalid physical count';END IF;UPDATE public.stocktake_items SET counted_qty=p_counted_qty WHERE id=p_item_id;END $$;

-- statement
CREATE FUNCTION public.kkmp_stocktake_cancel_v2(p_stocktake_id uuid,p_note text) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$ DECLARE st public.stocktakes%rowtype;BEGIN SELECT * INTO st FROM public.stocktakes WHERE id=p_stocktake_id FOR UPDATE;IF st.id IS NULL THEN RAISE EXCEPTION 'Stocktake not found';END IF;PERFORM kkmp_pos.require_manager(st.store_id);IF st.status='cancelled' THEN RETURN;END IF;IF st.status<>'counting' OR coalesce(length(trim(p_note)),0)=0 THEN RAISE EXCEPTION 'Cancel reason required';END IF;UPDATE public.stocktakes SET status='cancelled',notes=left(coalesce(notes,'')||' | Cancelled: '||p_note,1000) WHERE id=st.id;INSERT INTO public.audit_logs(store_id,actor_id,action,entity_type,entity_id) VALUES(st.store_id,auth.uid(),'stocktake_cancelled','stocktake',st.id::text);END $$;

-- statement
ALTER TABLE kkmp_finance.postings DROP CONSTRAINT postings_origin_check, ADD CONSTRAINT postings_origin_check CHECK(origin IN ('pos','marketplace','procurement','inventory'));

-- statement
CREATE FUNCTION public.kkmp_stocktake_complete_v2(p_stocktake_id uuid) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
DECLARE st public.stocktakes%rowtype;x record;i public.inventory%rowtype;delta integer;cost numeric;mv uuid;
BEGIN SELECT * INTO st FROM public.stocktakes WHERE id=p_stocktake_id FOR UPDATE;IF st.id IS NULL THEN RAISE EXCEPTION 'Stocktake not found';END IF;PERFORM kkmp_pos.require_manager(st.store_id);IF st.status='completed' THEN RETURN;END IF;IF st.status<>'counting' THEN RAISE EXCEPTION 'Stocktake not counting';END IF;
 IF NOT EXISTS(SELECT 1 FROM public.stocktake_items WHERE stocktake_id=st.id) OR EXISTS(SELECT 1 FROM public.stocktake_items si LEFT JOIN kkmp_ops.stocktake_baselines b ON b.item_id=si.id WHERE si.stocktake_id=st.id AND (b.item_id IS NULL OR si.counted_qty IS NULL OR si.counted_qty<b.reserved)) THEN RAISE EXCEPTION 'Counts incomplete, legacy or below reserved stock';END IF;
 IF (SELECT count(*) FROM public.inventory inv JOIN public.products p ON p.id=inv.product_id WHERE p.store_id=st.store_id)<>(SELECT count(*) FROM public.stocktake_items WHERE stocktake_id=st.id) THEN RAISE EXCEPTION 'Inventory set changed; restart stocktake';END IF;
 FOR x IN SELECT si.*,b.inventory_id,b.available,b.reserved FROM public.stocktake_items si JOIN kkmp_ops.stocktake_baselines b ON b.item_id=si.id WHERE si.stocktake_id=st.id ORDER BY b.inventory_id LOOP
 SELECT inv.* INTO i FROM public.inventory inv JOIN public.products p ON p.id=inv.product_id WHERE inv.id=x.inventory_id AND p.store_id=st.store_id AND inv.product_id=x.product_id AND inv.variant_id IS NOT DISTINCT FROM x.variant_id FOR UPDATE OF inv;
 IF i.id IS NULL OR i.available_qty<>x.available OR i.reserved_qty<>x.reserved THEN RAISE EXCEPTION 'Inventory changed; restart stocktake';END IF;
 delta:=x.counted_qty-x.reserved-x.available;
 IF delta<>0 THEN
 UPDATE public.inventory SET available_qty=available_qty+delta,updated_at=now() WHERE id=i.id;
 INSERT INTO public.inventory_movements(store_id,product_id,variant_id,movement_type,quantity,note,reference_id,actor_id) VALUES(st.store_id,i.product_id,i.variant_id,'adjustment',delta,'Physical stocktake',st.id,auth.uid()) RETURNING id INTO mv;
 SELECT unit_cost INTO cost FROM kkmp_pos.product_costs WHERE product_id=i.product_id;
 IF cost IS NULL OR abs(delta::numeric)*cost>9999999999999999.99 THEN PERFORM kkmp_finance.issue(st.store_id,'inventory',mv,'stocktake_cost_missing','Stock adjusted; valuation needs review.');ELSE PERFORM kkmp_finance.post_pair(st.store_id,'inventory',mv,'stocktake','adjustment',now(),CASE WHEN delta>0 THEN 'inventory' ELSE 'inventory_shrinkage' END,CASE WHEN delta>0 THEN 'inventory_adjustment_gain' ELSE 'inventory' END,abs(delta::numeric)*cost);END IF;
 END IF;END LOOP;
 UPDATE public.stocktakes SET status='completed',completed_at=now() WHERE id=st.id;INSERT INTO public.audit_logs(store_id,actor_id,action,entity_type,entity_id) VALUES(st.store_id,auth.uid(),'stocktake_completed','stocktake',st.id::text);
END $$;

-- statement
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA kkmp_ops FROM PUBLIC,anon,authenticated,kkmp_authenticated_permissions;

-- statement
REVOKE INSERT,UPDATE,DELETE ON public.purchase_orders,public.purchase_order_items,public.stocktakes,public.stocktake_items FROM PUBLIC,anon,authenticated,kkmp_authenticated_permissions;

-- statement
REVOKE EXECUTE ON FUNCTION public.add_purchase_order_item(uuid,uuid,uuid,integer,numeric),public.receive_purchase_order(uuid,jsonb),public.complete_stocktake(uuid) FROM PUBLIC,anon,authenticated,kkmp_authenticated_permissions;

-- statement
REVOKE ALL ON FUNCTION public.kkmp_po_create_v1(uuid,uuid,uuid,text,timestamptz) FROM PUBLIC,anon;

-- statement
GRANT EXECUTE ON FUNCTION public.kkmp_po_create_v1(uuid,uuid,uuid,text,timestamptz) TO authenticated,kkmp_authenticated_permissions;

-- statement
REVOKE ALL ON FUNCTION public.kkmp_po_add_item_v1(uuid,uuid,uuid,uuid,integer,numeric) FROM PUBLIC,anon;

-- statement
GRANT EXECUTE ON FUNCTION public.kkmp_po_add_item_v1(uuid,uuid,uuid,uuid,integer,numeric) TO authenticated,kkmp_authenticated_permissions;

-- statement
REVOKE ALL ON FUNCTION public.kkmp_po_order_v1(uuid) FROM PUBLIC,anon;

-- statement
GRANT EXECUTE ON FUNCTION public.kkmp_po_order_v1(uuid) TO authenticated,kkmp_authenticated_permissions;

-- statement
REVOKE ALL ON FUNCTION public.kkmp_po_receive_v2(uuid,uuid,jsonb) FROM PUBLIC,anon;

-- statement
GRANT EXECUTE ON FUNCTION public.kkmp_po_receive_v2(uuid,uuid,jsonb) TO authenticated,kkmp_authenticated_permissions;

-- statement
REVOKE ALL ON FUNCTION public.kkmp_stocktake_create_v2(uuid,uuid,text) FROM PUBLIC,anon;

-- statement
GRANT EXECUTE ON FUNCTION public.kkmp_stocktake_create_v2(uuid,uuid,text) TO authenticated,kkmp_authenticated_permissions;

-- statement
REVOKE ALL ON FUNCTION public.kkmp_stocktake_count_v2(uuid,integer) FROM PUBLIC,anon;

-- statement
GRANT EXECUTE ON FUNCTION public.kkmp_stocktake_count_v2(uuid,integer) TO authenticated,kkmp_authenticated_permissions;

-- statement
REVOKE ALL ON FUNCTION public.kkmp_stocktake_cancel_v2(uuid,text) FROM PUBLIC,anon;

-- statement
GRANT EXECUTE ON FUNCTION public.kkmp_stocktake_cancel_v2(uuid,text) TO authenticated,kkmp_authenticated_permissions;

-- statement
REVOKE ALL ON FUNCTION public.kkmp_stocktake_complete_v2(uuid) FROM PUBLIC,anon;

-- statement
GRANT EXECUTE ON FUNCTION public.kkmp_stocktake_complete_v2(uuid) TO authenticated,kkmp_authenticated_permissions;
