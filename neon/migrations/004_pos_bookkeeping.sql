-- POS / bookkeeping foundation; apply only after review. No legacy table replacement.
-- Run each -- statement block in order within one transaction.
-- statement
CREATE SCHEMA kkmp_pos;

-- statement
REVOKE ALL ON SCHEMA kkmp_pos FROM PUBLIC, anon, authenticated, kkmp_authenticated_permissions;

-- statement
CREATE TABLE kkmp_pos.shifts(id uuid PRIMARY KEY DEFAULT gen_random_uuid(),store_id uuid NOT NULL REFERENCES public.stores(id),cashier_id uuid NOT NULL REFERENCES auth.users(id),opening_cash numeric(18,2) NOT NULL CHECK(opening_cash>=0),opened_at timestamptz NOT NULL DEFAULT now(),closed_at timestamptz,counted_cash numeric(18,2) CHECK(counted_cash>=0),expected_cash numeric(18,2),close_note text, CHECK((closed_at IS NULL AND counted_cash IS NULL AND expected_cash IS NULL) OR (closed_at IS NOT NULL AND counted_cash IS NOT NULL AND expected_cash IS NOT NULL)));

-- statement
CREATE UNIQUE INDEX pos_one_open_shift ON kkmp_pos.shifts(store_id,cashier_id) WHERE closed_at IS NULL;

-- statement
CREATE TABLE kkmp_pos.sales(id uuid PRIMARY KEY DEFAULT gen_random_uuid(),shift_id uuid NOT NULL REFERENCES kkmp_pos.shifts(id),request_id uuid NOT NULL,method text NOT NULL CHECK(method IN ('cash','noncash')),total numeric(18,2) NOT NULL CHECK(total>0),cost numeric(18,2) NOT NULL CHECK(cost>=0),tendered numeric(18,2) NOT NULL CHECK(tendered>=total),reference text,created_at timestamptz NOT NULL DEFAULT now(),UNIQUE(shift_id,request_id));

-- statement
CREATE TABLE kkmp_pos.sale_items(id uuid PRIMARY KEY DEFAULT gen_random_uuid(),sale_id uuid NOT NULL REFERENCES kkmp_pos.sales(id),inventory_id uuid NOT NULL,product_id uuid NOT NULL,variant_id uuid,product_name text NOT NULL,variant_name text,quantity integer NOT NULL CHECK(quantity>0),unit_price numeric(18,2) NOT NULL CHECK(unit_price>=0),unit_cost numeric(18,2) NOT NULL CHECK(unit_cost>=0),UNIQUE(sale_id,inventory_id));

-- statement
CREATE TABLE kkmp_pos.expenses(id uuid PRIMARY KEY DEFAULT gen_random_uuid(),shift_id uuid NOT NULL REFERENCES kkmp_pos.shifts(id),request_id uuid NOT NULL,amount numeric(18,2) NOT NULL CHECK(amount>0),description text NOT NULL CHECK(length(trim(description))>0),created_at timestamptz NOT NULL DEFAULT now(),UNIQUE(shift_id,request_id));

-- statement
CREATE TABLE kkmp_pos.journal(id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,store_id uuid NOT NULL REFERENCES public.stores(id),shift_id uuid NOT NULL REFERENCES kkmp_pos.shifts(id),source_id uuid NOT NULL,source_type text NOT NULL CHECK(source_type IN ('sale','expense')),debit text NOT NULL CHECK(debit IN ('cash_drawer','noncash_clearing','sales','inventory','cogs','operating_expense')),credit text NOT NULL CHECK(credit IN ('cash_drawer','noncash_clearing','sales','inventory','cogs','operating_expense')),amount numeric(18,2) NOT NULL CHECK(amount>0),posted_at timestamptz NOT NULL DEFAULT now(),CHECK(debit<>credit),UNIQUE(source_id,debit,credit));

-- statement
CREATE INDEX pos_journal_store_date ON kkmp_pos.journal(store_id,posted_at);

-- statement
ALTER TABLE kkmp_pos.shifts ENABLE ROW LEVEL SECURITY;

-- statement
ALTER TABLE kkmp_pos.sales ENABLE ROW LEVEL SECURITY;

-- statement
ALTER TABLE kkmp_pos.sale_items ENABLE ROW LEVEL SECURITY;

-- statement
ALTER TABLE kkmp_pos.expenses ENABLE ROW LEVEL SECURITY;

-- statement
ALTER TABLE kkmp_pos.journal ENABLE ROW LEVEL SECURITY;

-- statement
REVOKE ALL ON ALL TABLES IN SCHEMA kkmp_pos FROM PUBLIC,anon,authenticated,kkmp_authenticated_permissions;

-- statement
CREATE FUNCTION kkmp_pos.require_staff(p_store uuid) RETURNS void LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog,public AS $$ BEGIN IF auth.role() IS DISTINCT FROM 'authenticated' OR auth.uid() IS NULL OR NOT coalesce(public.is_store_staff(p_store),false) THEN RAISE EXCEPTION 'POS access denied' USING ERRCODE='42501'; END IF; END $$;

-- statement
CREATE FUNCTION kkmp_pos.manager(p_store uuid) RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog,public AS $$ SELECT auth.role()='authenticated' AND auth.uid() IS NOT NULL AND (coalesce(public.is_platform_super_admin(),false) OR EXISTS(SELECT 1 FROM public.store_members WHERE store_id=p_store AND user_id=auth.uid() AND role IN ('owner','admin'))) $$;

-- statement
CREATE FUNCTION kkmp_pos.require_manager(p_store uuid) RETURNS void LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog,public AS $$ BEGIN IF NOT coalesce(kkmp_pos.manager(p_store),false) THEN RAISE EXCEPTION 'Manager access required' USING ERRCODE='42501'; END IF; END $$;

-- statement
CREATE FUNCTION kkmp_pos.cash_expected(p_shift uuid) RETURNS numeric LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog,public AS $$ SELECT s.opening_cash+coalesce((SELECT sum(total) FROM kkmp_pos.sales WHERE shift_id=s.id AND method='cash'),0)-coalesce((SELECT sum(amount) FROM kkmp_pos.expenses WHERE shift_id=s.id),0) FROM kkmp_pos.shifts s WHERE s.id=p_shift $$;

-- statement
CREATE FUNCTION public.kkmp_pos_catalog_v1(p_store_id uuid) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog,public AS $$ DECLARE result jsonb; BEGIN PERFORM kkmp_pos.require_staff(p_store_id); SELECT coalesce(jsonb_agg(to_jsonb(t)),'[]'::jsonb) INTO result FROM (SELECT i.id AS inventory_id,p.id AS product_id,p.name AS product_name,v.name AS variant_name,coalesce(v.sku,p.sku) AS sku,coalesce(v.barcode,p.barcode) AS barcode,coalesce(v.price_override,p.price) AS price,i.available_qty,p.cost_price IS NOT NULL AS has_cost,CASE WHEN kkmp_pos.manager(p_store_id) THEN p.cost_price END AS cost_price FROM public.inventory i JOIN public.products p ON p.id=i.product_id LEFT JOIN public.product_variants v ON v.id=i.variant_id AND v.product_id=p.id WHERE p.store_id=p_store_id AND p.status='active' AND (i.variant_id IS NULL OR v.is_active) AND (i.variant_id IS NOT NULL OR NOT EXISTS(SELECT 1 FROM public.product_variants vv WHERE vv.product_id=p.id AND vv.is_active)) ORDER BY p.name,i.id LIMIT 500) t; RETURN result; END $$;

-- statement
CREATE FUNCTION public.kkmp_pos_state_v1(p_store_id uuid) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog,public AS $$ DECLARE s kkmp_pos.shifts%rowtype; BEGIN PERFORM kkmp_pos.require_staff(p_store_id); SELECT * INTO s FROM kkmp_pos.shifts WHERE store_id=p_store_id AND cashier_id=auth.uid() AND closed_at IS NULL; RETURN jsonb_build_object('manager',kkmp_pos.manager(p_store_id),'shift',CASE WHEN s.id IS NULL THEN NULL ELSE to_jsonb(s)||jsonb_build_object('expected_cash',kkmp_pos.cash_expected(s.id)) END,'recent',coalesce((SELECT jsonb_agg(to_jsonb(t)) FROM (SELECT a.id,a.total,a.method,a.created_at FROM kkmp_pos.sales a JOIN kkmp_pos.shifts sh ON sh.id=a.shift_id WHERE sh.store_id=p_store_id AND sh.cashier_id=auth.uid() ORDER BY a.created_at DESC LIMIT 20)t),'[]'::jsonb),'last_closed',(SELECT to_jsonb(t) FROM (SELECT id,closed_at,counted_cash,expected_cash,counted_cash-expected_cash AS variance FROM kkmp_pos.shifts WHERE store_id=p_store_id AND cashier_id=auth.uid() AND closed_at IS NOT NULL ORDER BY closed_at DESC LIMIT 1)t)); END $$;

-- statement
CREATE FUNCTION public.kkmp_pos_open_v1(p_store_id uuid,p_opening_cash numeric) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$ DECLARE s uuid; BEGIN PERFORM kkmp_pos.require_staff(p_store_id); IF p_opening_cash IS NULL OR p_opening_cash<0 OR p_opening_cash>1000000000 OR round(p_opening_cash,2)<>p_opening_cash THEN RAISE EXCEPTION 'Invalid opening cash'; END IF; PERFORM pg_advisory_xact_lock(hashtextextended(p_store_id::text||':'||auth.uid()::text,0)); SELECT id INTO s FROM kkmp_pos.shifts WHERE store_id=p_store_id AND cashier_id=auth.uid() AND closed_at IS NULL; IF s IS NOT NULL THEN RETURN s; END IF; INSERT INTO kkmp_pos.shifts(store_id,cashier_id,opening_cash) VALUES(p_store_id,auth.uid(),p_opening_cash) RETURNING id INTO s; INSERT INTO public.audit_logs(store_id,actor_id,action,entity_type,entity_id) VALUES(p_store_id,auth.uid(),'pos_shift_open','pos_shift',s::text); RETURN s; END $$;

-- statement
CREATE FUNCTION public.kkmp_pos_set_cost_v1(p_store_id uuid,p_product_id uuid,p_cost numeric) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$ DECLARE old_cost numeric; BEGIN PERFORM kkmp_pos.require_manager(p_store_id); IF p_cost IS NULL OR p_cost<0 OR p_cost>1000000000 OR round(p_cost,2)<>p_cost THEN RAISE EXCEPTION 'Invalid cost'; END IF; SELECT cost_price INTO old_cost FROM public.products WHERE id=p_product_id AND store_id=p_store_id FOR UPDATE; IF NOT FOUND THEN RAISE EXCEPTION 'Product not found'; END IF; UPDATE public.products SET cost_price=p_cost,updated_at=now() WHERE id=p_product_id AND store_id=p_store_id; INSERT INTO public.audit_logs(store_id,actor_id,action,entity_type,entity_id,old_value,new_value) VALUES(p_store_id,auth.uid(),'pos_cost_set','product',p_product_id::text,jsonb_build_object('cost_price',old_cost),jsonb_build_object('cost_price',p_cost)); END $$;

-- statement
CREATE FUNCTION public.kkmp_pos_sale_v1(p_shift_id uuid,p_request_id uuid,p_items jsonb,p_method text,p_tendered numeric,p_expected_total numeric,p_reference text DEFAULT NULL) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$ DECLARE sh kkmp_pos.shifts%rowtype; sale_id uuid; x record; line record; total numeric:=0; cost numeric:=0; snapshot jsonb:='[]'::jsonb; BEGIN
 SELECT * INTO sh FROM kkmp_pos.shifts WHERE id=p_shift_id FOR UPDATE; IF sh.id IS NULL OR sh.cashier_id IS DISTINCT FROM auth.uid() THEN RAISE EXCEPTION 'Shift not found' USING ERRCODE='42501'; END IF; PERFORM kkmp_pos.require_staff(sh.store_id);
 IF p_request_id IS NULL THEN RAISE EXCEPTION 'Request ID required'; END IF;
 SELECT id INTO sale_id FROM kkmp_pos.sales WHERE shift_id=sh.id AND request_id=p_request_id; IF sale_id IS NOT NULL THEN RETURN sale_id; END IF;
 IF sh.closed_at IS NOT NULL THEN RAISE EXCEPTION 'Shift closed'; END IF;
 IF p_method IS NULL OR p_method NOT IN ('cash','noncash') OR p_tendered IS NULL OR p_tendered<0 OR p_tendered>1000000000 OR round(p_tendered,2)<>p_tendered OR p_expected_total IS NULL OR p_expected_total<=0 OR p_expected_total>1000000000 THEN RAISE EXCEPTION 'Invalid payment'; END IF;
 IF p_method='noncash' AND coalesce(length(trim(p_reference)),0)=0 THEN RAISE EXCEPTION 'Noncash reference required'; END IF;
 IF p_items IS NULL OR jsonb_typeof(p_items)<>'array' THEN RAISE EXCEPTION 'Invalid basket'; END IF;
 IF jsonb_array_length(p_items)<1 OR jsonb_array_length(p_items)>100 THEN RAISE EXCEPTION 'Invalid basket size'; END IF;
 IF (SELECT count(DISTINCT (v->>'inventory_id')) FROM jsonb_array_elements(p_items)v)<>jsonb_array_length(p_items) THEN RAISE EXCEPTION 'Duplicate or invalid line'; END IF;
 FOR x IN SELECT (v->>'inventory_id')::uuid AS inv_id,(v->>'quantity')::integer AS qty FROM jsonb_array_elements(p_items)v ORDER BY 1 LOOP
  IF x.qty IS NULL OR x.qty<1 OR x.qty>999 THEN RAISE EXCEPTION 'Invalid quantity'; END IF;
  SELECT i.id AS inv_id,i.product_id,i.variant_id,i.available_qty,p.name AS product_name,p.cost_price,coalesce(v.price_override,p.price) AS price,v.name AS variant_name INTO line FROM public.inventory i JOIN public.products p ON p.id=i.product_id LEFT JOIN public.product_variants v ON v.id=i.variant_id AND v.product_id=p.id WHERE i.id=x.inv_id AND p.store_id=sh.store_id AND p.status='active' AND (i.variant_id IS NULL OR v.is_active) AND (i.variant_id IS NOT NULL OR NOT EXISTS(SELECT 1 FROM public.product_variants vv WHERE vv.product_id=p.id AND vv.is_active)) FOR UPDATE OF i;
  IF NOT FOUND OR line.available_qty<x.qty THEN RAISE EXCEPTION 'Product or stock unavailable'; END IF;
  IF line.cost_price IS NULL THEN RAISE EXCEPTION 'Product cost missing'; END IF;
  IF line.price<>round(line.price,2) OR line.cost_price<>round(line.cost_price,2) THEN RAISE EXCEPTION 'Invalid product price precision'; END IF;
  total:=total+line.price*x.qty;cost:=cost+line.cost_price*x.qty;
  snapshot:=snapshot||jsonb_build_array(jsonb_build_object('inventory_id',line.inv_id,'product_id',line.product_id,'variant_id',line.variant_id,'product_name',line.product_name,'variant_name',line.variant_name,'quantity',x.qty,'unit_price',line.price,'unit_cost',line.cost_price));
 END LOOP;
 IF total<=0 OR total<>p_expected_total OR p_tendered<total OR (p_method='noncash' AND p_tendered<>total) THEN RAISE EXCEPTION 'Price changed or payment insufficient'; END IF;
 INSERT INTO kkmp_pos.sales(shift_id,request_id,method,total,cost,tendered,reference) VALUES(sh.id,p_request_id,p_method,total,cost,p_tendered,left(nullif(trim(p_reference),''),120)) RETURNING id INTO sale_id;
 FOR line IN SELECT * FROM jsonb_to_recordset(snapshot) AS t(inventory_id uuid,product_id uuid,variant_id uuid,product_name text,variant_name text,quantity integer,unit_price numeric,unit_cost numeric) LOOP
  INSERT INTO kkmp_pos.sale_items(sale_id,inventory_id,product_id,variant_id,product_name,variant_name,quantity,unit_price,unit_cost) VALUES(sale_id,line.inventory_id,line.product_id,line.variant_id,line.product_name,line.variant_name,line.quantity,line.unit_price,line.unit_cost);
  UPDATE public.inventory SET available_qty=available_qty-line.quantity,updated_at=now() WHERE id=line.inventory_id;
  INSERT INTO public.inventory_movements(store_id,product_id,variant_id,movement_type,quantity,note,reference_id,actor_id) VALUES(sh.store_id,line.product_id,line.variant_id,'sale',-line.quantity,'POS sale',sale_id,auth.uid());
 END LOOP;
 INSERT INTO kkmp_pos.journal(store_id,shift_id,source_id,source_type,debit,credit,amount) VALUES(sh.store_id,sh.id,sale_id,'sale',CASE WHEN p_method='cash' THEN 'cash_drawer' ELSE 'noncash_clearing' END,'sales',total);
 IF cost>0 THEN INSERT INTO kkmp_pos.journal(store_id,shift_id,source_id,source_type,debit,credit,amount) VALUES(sh.store_id,sh.id,sale_id,'sale','cogs','inventory',cost); END IF;
 INSERT INTO public.audit_logs(store_id,actor_id,action,entity_type,entity_id,new_value) VALUES(sh.store_id,auth.uid(),'pos_sale','pos_sale',sale_id::text,jsonb_build_object('total',total,'method',p_method));
 RETURN sale_id; END $$;

-- statement
CREATE FUNCTION public.kkmp_pos_expense_v1(p_shift_id uuid,p_request_id uuid,p_amount numeric,p_description text) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$ DECLARE sh kkmp_pos.shifts%rowtype; x uuid; BEGIN SELECT * INTO sh FROM kkmp_pos.shifts WHERE id=p_shift_id FOR UPDATE; IF sh.id IS NULL OR sh.cashier_id IS DISTINCT FROM auth.uid() THEN RAISE EXCEPTION 'Shift not found' USING ERRCODE='42501'; END IF; PERFORM kkmp_pos.require_staff(sh.store_id); IF p_request_id IS NULL THEN RAISE EXCEPTION 'Request ID required'; END IF; SELECT id INTO x FROM kkmp_pos.expenses WHERE shift_id=sh.id AND request_id=p_request_id; IF x IS NOT NULL THEN RETURN x; END IF; IF sh.closed_at IS NOT NULL OR p_amount IS NULL OR p_amount<=0 OR p_amount>kkmp_pos.cash_expected(sh.id) OR round(p_amount,2)<>p_amount OR coalesce(length(trim(p_description)),0)=0 THEN RAISE EXCEPTION 'Invalid expense or insufficient cash'; END IF; INSERT INTO kkmp_pos.expenses(shift_id,request_id,amount,description) VALUES(sh.id,p_request_id,p_amount,left(trim(p_description),500)) RETURNING id INTO x; INSERT INTO kkmp_pos.journal(store_id,shift_id,source_id,source_type,debit,credit,amount) VALUES(sh.store_id,sh.id,x,'expense','operating_expense','cash_drawer',p_amount); INSERT INTO public.audit_logs(store_id,actor_id,action,entity_type,entity_id,new_value) VALUES(sh.store_id,auth.uid(),'pos_expense','pos_expense',x::text,jsonb_build_object('amount',p_amount)); RETURN x; END $$;

-- statement
CREATE FUNCTION public.kkmp_pos_close_v1(p_shift_id uuid,p_counted_cash numeric,p_note text DEFAULT NULL) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$ DECLARE sh kkmp_pos.shifts%rowtype; expected numeric; BEGIN SELECT * INTO sh FROM kkmp_pos.shifts WHERE id=p_shift_id FOR UPDATE; IF sh.id IS NULL OR sh.cashier_id IS DISTINCT FROM auth.uid() THEN RAISE EXCEPTION 'Shift not found' USING ERRCODE='42501'; END IF; PERFORM kkmp_pos.require_staff(sh.store_id); IF sh.closed_at IS NOT NULL THEN RETURN jsonb_build_object('expected_cash',sh.expected_cash,'counted_cash',sh.counted_cash,'variance',sh.counted_cash-sh.expected_cash); END IF; IF p_counted_cash IS NULL OR p_counted_cash<0 OR p_counted_cash>1000000000 OR round(p_counted_cash,2)<>p_counted_cash THEN RAISE EXCEPTION 'Invalid cash count'; END IF; expected:=kkmp_pos.cash_expected(sh.id); IF p_counted_cash<>expected AND coalesce(length(trim(p_note)),0)=0 THEN RAISE EXCEPTION 'Variance explanation required'; END IF; UPDATE kkmp_pos.shifts SET closed_at=now(),counted_cash=p_counted_cash,expected_cash=expected,close_note=left(p_note,500) WHERE id=sh.id; INSERT INTO public.audit_logs(store_id,actor_id,action,entity_type,entity_id,new_value) VALUES(sh.store_id,auth.uid(),'pos_shift_close','pos_shift',sh.id::text,jsonb_build_object('expected',expected,'counted',p_counted_cash)); RETURN jsonb_build_object('expected_cash',expected,'counted_cash',p_counted_cash,'variance',p_counted_cash-expected); END $$;

-- statement
CREATE FUNCTION public.kkmp_pos_receipt_v1(p_sale_id uuid) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog,public AS $$ DECLARE a kkmp_pos.sales%rowtype; sh kkmp_pos.shifts%rowtype; BEGIN SELECT * INTO a FROM kkmp_pos.sales WHERE id=p_sale_id; SELECT * INTO sh FROM kkmp_pos.shifts WHERE id=a.shift_id; IF sh.id IS NULL THEN RAISE EXCEPTION 'Receipt not found'; END IF; PERFORM kkmp_pos.require_staff(sh.store_id); IF sh.cashier_id IS DISTINCT FROM auth.uid() AND NOT coalesce(kkmp_pos.manager(sh.store_id),false) THEN RAISE EXCEPTION 'Receipt access denied' USING ERRCODE='42501'; END IF; RETURN jsonb_build_object('id',a.id,'created_at',a.created_at,'total',a.total,'tendered',a.tendered,'change',a.tendered-a.total,'method',a.method,'reference',a.reference,'store_name',(SELECT name FROM public.stores WHERE id=sh.store_id),'items',coalesce((SELECT jsonb_agg(jsonb_build_object('name',product_name,'variant',variant_name,'qty',quantity,'price',unit_price)) FROM kkmp_pos.sale_items WHERE sale_id=a.id),'[]'::jsonb)); END $$;

-- statement
CREATE FUNCTION public.kkmp_pos_report_v1(p_store_id uuid,p_from date,p_to date) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog,public AS $$ DECLARE lo timestamptz;hi timestamptz; BEGIN PERFORM kkmp_pos.require_manager(p_store_id); IF p_from IS NULL OR p_to IS NULL OR p_to<p_from OR p_to-p_from>366 THEN RAISE EXCEPTION 'Invalid report period'; END IF; lo:=p_from::timestamp AT TIME ZONE 'Asia/Jakarta';hi:=(p_to+1)::timestamp AT TIME ZONE 'Asia/Jakarta'; RETURN jsonb_build_object('sales',coalesce((SELECT sum(amount) FROM kkmp_pos.journal WHERE store_id=p_store_id AND credit='sales' AND posted_at>=lo AND posted_at<hi),0),'cogs',coalesce((SELECT sum(amount) FROM kkmp_pos.journal WHERE store_id=p_store_id AND debit='cogs' AND posted_at>=lo AND posted_at<hi),0),'expense',coalesce((SELECT sum(amount) FROM kkmp_pos.journal WHERE store_id=p_store_id AND debit='operating_expense' AND posted_at>=lo AND posted_at<hi),0),'cash_in',coalesce((SELECT sum(amount) FROM kkmp_pos.journal WHERE store_id=p_store_id AND debit='cash_drawer' AND posted_at>=lo AND posted_at<hi),0),'noncash_in',coalesce((SELECT sum(amount) FROM kkmp_pos.journal WHERE store_id=p_store_id AND debit='noncash_clearing' AND posted_at>=lo AND posted_at<hi),0),'count',(SELECT count(*) FROM kkmp_pos.journal WHERE store_id=p_store_id AND posted_at>=lo AND posted_at<hi),'journal',coalesce((SELECT jsonb_agg(to_jsonb(t)) FROM (SELECT id,posted_at,source_id,source_type,debit,credit,amount FROM kkmp_pos.journal WHERE store_id=p_store_id AND posted_at>=lo AND posted_at<hi ORDER BY posted_at DESC,id DESC LIMIT 500)t),'[]'::jsonb),'closed_shifts',coalesce((SELECT jsonb_agg(to_jsonb(t)) FROM (SELECT id,opened_at,closed_at,opening_cash,expected_cash,counted_cash,counted_cash-expected_cash AS variance,close_note FROM kkmp_pos.shifts WHERE store_id=p_store_id AND closed_at>=lo AND closed_at<hi ORDER BY closed_at DESC LIMIT 100)t),'[]'::jsonb)); END $$;

-- statement
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA kkmp_pos FROM PUBLIC,anon,authenticated,kkmp_authenticated_permissions;

-- statement
REVOKE ALL ON FUNCTION public.kkmp_pos_catalog_v1(uuid) FROM PUBLIC, anon;

-- statement
GRANT EXECUTE ON FUNCTION public.kkmp_pos_catalog_v1(uuid) TO authenticated, kkmp_authenticated_permissions;

-- statement
REVOKE ALL ON FUNCTION public.kkmp_pos_state_v1(uuid) FROM PUBLIC, anon;

-- statement
GRANT EXECUTE ON FUNCTION public.kkmp_pos_state_v1(uuid) TO authenticated, kkmp_authenticated_permissions;

-- statement
REVOKE ALL ON FUNCTION public.kkmp_pos_open_v1(uuid,numeric) FROM PUBLIC, anon;

-- statement
GRANT EXECUTE ON FUNCTION public.kkmp_pos_open_v1(uuid,numeric) TO authenticated, kkmp_authenticated_permissions;

-- statement
REVOKE ALL ON FUNCTION public.kkmp_pos_set_cost_v1(uuid,uuid,numeric) FROM PUBLIC, anon;

-- statement
GRANT EXECUTE ON FUNCTION public.kkmp_pos_set_cost_v1(uuid,uuid,numeric) TO authenticated, kkmp_authenticated_permissions;

-- statement
REVOKE ALL ON FUNCTION public.kkmp_pos_sale_v1(uuid,uuid,jsonb,text,numeric,numeric,text) FROM PUBLIC, anon;

-- statement
GRANT EXECUTE ON FUNCTION public.kkmp_pos_sale_v1(uuid,uuid,jsonb,text,numeric,numeric,text) TO authenticated, kkmp_authenticated_permissions;

-- statement
REVOKE ALL ON FUNCTION public.kkmp_pos_expense_v1(uuid,uuid,numeric,text) FROM PUBLIC, anon;

-- statement
GRANT EXECUTE ON FUNCTION public.kkmp_pos_expense_v1(uuid,uuid,numeric,text) TO authenticated, kkmp_authenticated_permissions;

-- statement
REVOKE ALL ON FUNCTION public.kkmp_pos_close_v1(uuid,numeric,text) FROM PUBLIC, anon;

-- statement
GRANT EXECUTE ON FUNCTION public.kkmp_pos_close_v1(uuid,numeric,text) TO authenticated, kkmp_authenticated_permissions;

-- statement
REVOKE ALL ON FUNCTION public.kkmp_pos_receipt_v1(uuid) FROM PUBLIC, anon;

-- statement
GRANT EXECUTE ON FUNCTION public.kkmp_pos_receipt_v1(uuid) TO authenticated, kkmp_authenticated_permissions;

-- statement
REVOKE ALL ON FUNCTION public.kkmp_pos_report_v1(uuid,date,date) FROM PUBLIC, anon;

-- statement
GRANT EXECUTE ON FUNCTION public.kkmp_pos_report_v1(uuid,date,date) TO authenticated, kkmp_authenticated_permissions;
