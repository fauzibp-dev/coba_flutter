BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '90s';
-- Production admin on the Supabase store used by Android.
-- Web ledgers and transactions use private schemas and role-checked RPCs.
-- The existing Android purchase, payment, and stocktake endpoints retain their signatures.

-- 004_pos_bookkeeping.sql

CREATE SCHEMA kkmp_pos;

REVOKE ALL ON SCHEMA kkmp_pos FROM PUBLIC, anon, authenticated;

CREATE TABLE kkmp_pos.shifts(id uuid PRIMARY KEY DEFAULT gen_random_uuid(),store_id uuid NOT NULL REFERENCES public.stores(id),cashier_id uuid NOT NULL REFERENCES auth.users(id),opening_cash numeric(18,2) NOT NULL CHECK(opening_cash>=0),opened_at timestamptz NOT NULL DEFAULT now(),closed_at timestamptz,counted_cash numeric(18,2) CHECK(counted_cash>=0),expected_cash numeric(18,2),close_note text, CHECK((closed_at IS NULL AND counted_cash IS NULL AND expected_cash IS NULL) OR (closed_at IS NOT NULL AND counted_cash IS NOT NULL AND expected_cash IS NOT NULL)));

CREATE UNIQUE INDEX pos_one_open_shift ON kkmp_pos.shifts(store_id,cashier_id) WHERE closed_at IS NULL;

CREATE TABLE kkmp_pos.sales(id uuid PRIMARY KEY DEFAULT gen_random_uuid(),shift_id uuid NOT NULL REFERENCES kkmp_pos.shifts(id),request_id uuid NOT NULL,method text NOT NULL CHECK(method IN ('cash','noncash')),total numeric(18,2) NOT NULL CHECK(total>0),cost numeric(18,2) NOT NULL CHECK(cost>=0),tendered numeric(18,2) NOT NULL CHECK(tendered>=total),reference text,created_at timestamptz NOT NULL DEFAULT now(),UNIQUE(shift_id,request_id));

CREATE TABLE kkmp_pos.sale_items(id uuid PRIMARY KEY DEFAULT gen_random_uuid(),sale_id uuid NOT NULL REFERENCES kkmp_pos.sales(id),inventory_id uuid NOT NULL,product_id uuid NOT NULL,variant_id uuid,product_name text NOT NULL,variant_name text,quantity integer NOT NULL CHECK(quantity>0),unit_price numeric(18,2) NOT NULL CHECK(unit_price>=0),unit_cost numeric(18,2) NOT NULL CHECK(unit_cost>=0),UNIQUE(sale_id,inventory_id));

CREATE TABLE kkmp_pos.expenses(id uuid PRIMARY KEY DEFAULT gen_random_uuid(),shift_id uuid NOT NULL REFERENCES kkmp_pos.shifts(id),request_id uuid NOT NULL,amount numeric(18,2) NOT NULL CHECK(amount>0),description text NOT NULL CHECK(length(trim(description))>0),created_at timestamptz NOT NULL DEFAULT now(),UNIQUE(shift_id,request_id));

CREATE TABLE kkmp_pos.journal(id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,store_id uuid NOT NULL REFERENCES public.stores(id),shift_id uuid NOT NULL REFERENCES kkmp_pos.shifts(id),source_id uuid NOT NULL,source_type text NOT NULL CHECK(source_type IN ('sale','expense')),debit text NOT NULL CHECK(debit IN ('cash_drawer','noncash_clearing','sales','inventory','cogs','operating_expense')),credit text NOT NULL CHECK(credit IN ('cash_drawer','noncash_clearing','sales','inventory','cogs','operating_expense')),amount numeric(18,2) NOT NULL CHECK(amount>0),posted_at timestamptz NOT NULL DEFAULT now(),CHECK(debit<>credit),UNIQUE(source_id,debit,credit));

CREATE INDEX pos_journal_store_date ON kkmp_pos.journal(store_id,posted_at);

ALTER TABLE kkmp_pos.shifts ENABLE ROW LEVEL SECURITY;

ALTER TABLE kkmp_pos.sales ENABLE ROW LEVEL SECURITY;

ALTER TABLE kkmp_pos.sale_items ENABLE ROW LEVEL SECURITY;

ALTER TABLE kkmp_pos.expenses ENABLE ROW LEVEL SECURITY;

ALTER TABLE kkmp_pos.journal ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON ALL TABLES IN SCHEMA kkmp_pos FROM PUBLIC,anon,authenticated;

CREATE FUNCTION kkmp_pos.require_staff(p_store uuid) RETURNS void LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog,public AS $$ BEGIN IF auth.role() IS DISTINCT FROM 'authenticated' OR auth.uid() IS NULL OR NOT coalesce(public.is_store_staff(p_store),false) THEN RAISE EXCEPTION 'POS access denied' USING ERRCODE='42501'; END IF; END $$;

CREATE FUNCTION kkmp_pos.manager(p_store uuid) RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog,public AS $$ SELECT auth.role()='authenticated' AND auth.uid() IS NOT NULL AND (coalesce(public.is_platform_super_admin(),false) OR EXISTS(SELECT 1 FROM public.store_members WHERE store_id=p_store AND user_id=auth.uid() AND role IN ('owner','admin'))) $$;

CREATE FUNCTION kkmp_pos.require_manager(p_store uuid) RETURNS void LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog,public AS $$ BEGIN IF NOT coalesce(kkmp_pos.manager(p_store),false) THEN RAISE EXCEPTION 'Manager access required' USING ERRCODE='42501'; END IF; END $$;

CREATE FUNCTION kkmp_pos.cash_expected(p_shift uuid) RETURNS numeric LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog,public AS $$ SELECT s.opening_cash+coalesce((SELECT sum(total) FROM kkmp_pos.sales WHERE shift_id=s.id AND method='cash'),0)-coalesce((SELECT sum(amount) FROM kkmp_pos.expenses WHERE shift_id=s.id),0) FROM kkmp_pos.shifts s WHERE s.id=p_shift $$;

CREATE FUNCTION public.kkmp_pos_catalog_v1(p_store_id uuid) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog,public AS $$ DECLARE result jsonb; BEGIN PERFORM kkmp_pos.require_staff(p_store_id); SELECT coalesce(jsonb_agg(to_jsonb(t)),'[]'::jsonb) INTO result FROM (SELECT i.id AS inventory_id,p.id AS product_id,p.name AS product_name,v.name AS variant_name,coalesce(v.sku,p.sku) AS sku,coalesce(v.barcode,p.barcode) AS barcode,coalesce(v.price_override,p.price) AS price,i.available_qty,p.cost_price IS NOT NULL AS has_cost,CASE WHEN kkmp_pos.manager(p_store_id) THEN p.cost_price END AS cost_price FROM public.inventory i JOIN public.products p ON p.id=i.product_id LEFT JOIN public.product_variants v ON v.id=i.variant_id AND v.product_id=p.id WHERE p.store_id=p_store_id AND p.status='active' AND (i.variant_id IS NULL OR v.is_active) AND (i.variant_id IS NOT NULL OR NOT EXISTS(SELECT 1 FROM public.product_variants vv WHERE vv.product_id=p.id AND vv.is_active)) ORDER BY p.name,i.id LIMIT 500) t; RETURN result; END $$;

CREATE FUNCTION public.kkmp_pos_state_v1(p_store_id uuid) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog,public AS $$ DECLARE s kkmp_pos.shifts%rowtype; BEGIN PERFORM kkmp_pos.require_staff(p_store_id); SELECT * INTO s FROM kkmp_pos.shifts WHERE store_id=p_store_id AND cashier_id=auth.uid() AND closed_at IS NULL; RETURN jsonb_build_object('manager',kkmp_pos.manager(p_store_id),'shift',CASE WHEN s.id IS NULL THEN NULL ELSE to_jsonb(s)||jsonb_build_object('expected_cash',kkmp_pos.cash_expected(s.id)) END,'recent',coalesce((SELECT jsonb_agg(to_jsonb(t)) FROM (SELECT a.id,a.total,a.method,a.created_at FROM kkmp_pos.sales a JOIN kkmp_pos.shifts sh ON sh.id=a.shift_id WHERE sh.store_id=p_store_id AND sh.cashier_id=auth.uid() ORDER BY a.created_at DESC LIMIT 20)t),'[]'::jsonb),'last_closed',(SELECT to_jsonb(t) FROM (SELECT id,closed_at,counted_cash,expected_cash,counted_cash-expected_cash AS variance FROM kkmp_pos.shifts WHERE store_id=p_store_id AND cashier_id=auth.uid() AND closed_at IS NOT NULL ORDER BY closed_at DESC LIMIT 1)t)); END $$;

CREATE FUNCTION public.kkmp_pos_open_v1(p_store_id uuid,p_opening_cash numeric) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$ DECLARE s uuid; BEGIN PERFORM kkmp_pos.require_staff(p_store_id); IF p_opening_cash IS NULL OR p_opening_cash<0 OR p_opening_cash>1000000000 OR round(p_opening_cash,2)<>p_opening_cash THEN RAISE EXCEPTION 'Invalid opening cash'; END IF; PERFORM pg_advisory_xact_lock(hashtextextended(p_store_id::text||':'||auth.uid()::text,0)); SELECT id INTO s FROM kkmp_pos.shifts WHERE store_id=p_store_id AND cashier_id=auth.uid() AND closed_at IS NULL; IF s IS NOT NULL THEN RETURN s; END IF; INSERT INTO kkmp_pos.shifts(store_id,cashier_id,opening_cash) VALUES(p_store_id,auth.uid(),p_opening_cash) RETURNING id INTO s; INSERT INTO public.audit_logs(store_id,actor_id,action,entity_type,entity_id) VALUES(p_store_id,auth.uid(),'pos_shift_open','pos_shift',s::text); RETURN s; END $$;

CREATE FUNCTION public.kkmp_pos_set_cost_v1(p_store_id uuid,p_product_id uuid,p_cost numeric) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$ DECLARE old_cost numeric; BEGIN PERFORM kkmp_pos.require_manager(p_store_id); IF p_cost IS NULL OR p_cost<0 OR p_cost>1000000000 OR round(p_cost,2)<>p_cost THEN RAISE EXCEPTION 'Invalid cost'; END IF; SELECT cost_price INTO old_cost FROM public.products WHERE id=p_product_id AND store_id=p_store_id FOR UPDATE; IF NOT FOUND THEN RAISE EXCEPTION 'Product not found'; END IF; UPDATE public.products SET cost_price=p_cost,updated_at=now() WHERE id=p_product_id AND store_id=p_store_id; INSERT INTO public.audit_logs(store_id,actor_id,action,entity_type,entity_id,old_value,new_value) VALUES(p_store_id,auth.uid(),'pos_cost_set','product',p_product_id::text,jsonb_build_object('cost_price',old_cost),jsonb_build_object('cost_price',p_cost)); END $$;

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

CREATE FUNCTION public.kkmp_pos_expense_v1(p_shift_id uuid,p_request_id uuid,p_amount numeric,p_description text) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$ DECLARE sh kkmp_pos.shifts%rowtype; x uuid; BEGIN SELECT * INTO sh FROM kkmp_pos.shifts WHERE id=p_shift_id FOR UPDATE; IF sh.id IS NULL OR sh.cashier_id IS DISTINCT FROM auth.uid() THEN RAISE EXCEPTION 'Shift not found' USING ERRCODE='42501'; END IF; PERFORM kkmp_pos.require_staff(sh.store_id); IF p_request_id IS NULL THEN RAISE EXCEPTION 'Request ID required'; END IF; SELECT id INTO x FROM kkmp_pos.expenses WHERE shift_id=sh.id AND request_id=p_request_id; IF x IS NOT NULL THEN RETURN x; END IF; IF sh.closed_at IS NOT NULL OR p_amount IS NULL OR p_amount<=0 OR p_amount>kkmp_pos.cash_expected(sh.id) OR round(p_amount,2)<>p_amount OR coalesce(length(trim(p_description)),0)=0 THEN RAISE EXCEPTION 'Invalid expense or insufficient cash'; END IF; INSERT INTO kkmp_pos.expenses(shift_id,request_id,amount,description) VALUES(sh.id,p_request_id,p_amount,left(trim(p_description),500)) RETURNING id INTO x; INSERT INTO kkmp_pos.journal(store_id,shift_id,source_id,source_type,debit,credit,amount) VALUES(sh.store_id,sh.id,x,'expense','operating_expense','cash_drawer',p_amount); INSERT INTO public.audit_logs(store_id,actor_id,action,entity_type,entity_id,new_value) VALUES(sh.store_id,auth.uid(),'pos_expense','pos_expense',x::text,jsonb_build_object('amount',p_amount)); RETURN x; END $$;

CREATE FUNCTION public.kkmp_pos_close_v1(p_shift_id uuid,p_counted_cash numeric,p_note text DEFAULT NULL) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$ DECLARE sh kkmp_pos.shifts%rowtype; expected numeric; BEGIN SELECT * INTO sh FROM kkmp_pos.shifts WHERE id=p_shift_id FOR UPDATE; IF sh.id IS NULL OR sh.cashier_id IS DISTINCT FROM auth.uid() THEN RAISE EXCEPTION 'Shift not found' USING ERRCODE='42501'; END IF; PERFORM kkmp_pos.require_staff(sh.store_id); IF sh.closed_at IS NOT NULL THEN RETURN jsonb_build_object('expected_cash',sh.expected_cash,'counted_cash',sh.counted_cash,'variance',sh.counted_cash-sh.expected_cash); END IF; IF p_counted_cash IS NULL OR p_counted_cash<0 OR p_counted_cash>1000000000 OR round(p_counted_cash,2)<>p_counted_cash THEN RAISE EXCEPTION 'Invalid cash count'; END IF; expected:=kkmp_pos.cash_expected(sh.id); IF p_counted_cash<>expected AND coalesce(length(trim(p_note)),0)=0 THEN RAISE EXCEPTION 'Variance explanation required'; END IF; UPDATE kkmp_pos.shifts SET closed_at=now(),counted_cash=p_counted_cash,expected_cash=expected,close_note=left(p_note,500) WHERE id=sh.id; INSERT INTO public.audit_logs(store_id,actor_id,action,entity_type,entity_id,new_value) VALUES(sh.store_id,auth.uid(),'pos_shift_close','pos_shift',sh.id::text,jsonb_build_object('expected',expected,'counted',p_counted_cash)); RETURN jsonb_build_object('expected_cash',expected,'counted_cash',p_counted_cash,'variance',p_counted_cash-expected); END $$;

CREATE FUNCTION public.kkmp_pos_receipt_v1(p_sale_id uuid) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog,public AS $$ DECLARE a kkmp_pos.sales%rowtype; sh kkmp_pos.shifts%rowtype; BEGIN SELECT * INTO a FROM kkmp_pos.sales WHERE id=p_sale_id; SELECT * INTO sh FROM kkmp_pos.shifts WHERE id=a.shift_id; IF sh.id IS NULL THEN RAISE EXCEPTION 'Receipt not found'; END IF; PERFORM kkmp_pos.require_staff(sh.store_id); IF sh.cashier_id IS DISTINCT FROM auth.uid() AND NOT coalesce(kkmp_pos.manager(sh.store_id),false) THEN RAISE EXCEPTION 'Receipt access denied' USING ERRCODE='42501'; END IF; RETURN jsonb_build_object('id',a.id,'created_at',a.created_at,'total',a.total,'tendered',a.tendered,'change',a.tendered-a.total,'method',a.method,'reference',a.reference,'store_name',(SELECT name FROM public.stores WHERE id=sh.store_id),'items',coalesce((SELECT jsonb_agg(jsonb_build_object('name',product_name,'variant',variant_name,'qty',quantity,'price',unit_price)) FROM kkmp_pos.sale_items WHERE sale_id=a.id),'[]'::jsonb)); END $$;

CREATE FUNCTION public.kkmp_pos_report_v1(p_store_id uuid,p_from date,p_to date) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog,public AS $$ DECLARE lo timestamptz;hi timestamptz; BEGIN PERFORM kkmp_pos.require_manager(p_store_id); IF p_from IS NULL OR p_to IS NULL OR p_to<p_from OR p_to-p_from>366 THEN RAISE EXCEPTION 'Invalid report period'; END IF; lo:=p_from::timestamp AT TIME ZONE 'Asia/Jakarta';hi:=(p_to+1)::timestamp AT TIME ZONE 'Asia/Jakarta'; RETURN jsonb_build_object('sales',coalesce((SELECT sum(amount) FROM kkmp_pos.journal WHERE store_id=p_store_id AND credit='sales' AND posted_at>=lo AND posted_at<hi),0),'cogs',coalesce((SELECT sum(amount) FROM kkmp_pos.journal WHERE store_id=p_store_id AND debit='cogs' AND posted_at>=lo AND posted_at<hi),0),'expense',coalesce((SELECT sum(amount) FROM kkmp_pos.journal WHERE store_id=p_store_id AND debit='operating_expense' AND posted_at>=lo AND posted_at<hi),0),'cash_in',coalesce((SELECT sum(amount) FROM kkmp_pos.journal WHERE store_id=p_store_id AND debit='cash_drawer' AND posted_at>=lo AND posted_at<hi),0),'noncash_in',coalesce((SELECT sum(amount) FROM kkmp_pos.journal WHERE store_id=p_store_id AND debit='noncash_clearing' AND posted_at>=lo AND posted_at<hi),0),'count',(SELECT count(*) FROM kkmp_pos.journal WHERE store_id=p_store_id AND posted_at>=lo AND posted_at<hi),'journal',coalesce((SELECT jsonb_agg(to_jsonb(t)) FROM (SELECT id,posted_at,source_id,source_type,debit,credit,amount FROM kkmp_pos.journal WHERE store_id=p_store_id AND posted_at>=lo AND posted_at<hi ORDER BY posted_at DESC,id DESC LIMIT 500)t),'[]'::jsonb),'closed_shifts',coalesce((SELECT jsonb_agg(to_jsonb(t)) FROM (SELECT id,opened_at,closed_at,opening_cash,expected_cash,counted_cash,counted_cash-expected_cash AS variance,close_note FROM kkmp_pos.shifts WHERE store_id=p_store_id AND closed_at>=lo AND closed_at<hi ORDER BY closed_at DESC LIMIT 100)t),'[]'::jsonb)); END $$;

REVOKE ALL ON ALL FUNCTIONS IN SCHEMA kkmp_pos FROM PUBLIC,anon,authenticated;

REVOKE ALL ON FUNCTION public.kkmp_pos_catalog_v1(uuid) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.kkmp_pos_catalog_v1(uuid) TO authenticated;

REVOKE ALL ON FUNCTION public.kkmp_pos_state_v1(uuid) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.kkmp_pos_state_v1(uuid) TO authenticated;

REVOKE ALL ON FUNCTION public.kkmp_pos_open_v1(uuid,numeric) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.kkmp_pos_open_v1(uuid,numeric) TO authenticated;

REVOKE ALL ON FUNCTION public.kkmp_pos_set_cost_v1(uuid,uuid,numeric) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.kkmp_pos_set_cost_v1(uuid,uuid,numeric) TO authenticated;

REVOKE ALL ON FUNCTION public.kkmp_pos_sale_v1(uuid,uuid,jsonb,text,numeric,numeric,text) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.kkmp_pos_sale_v1(uuid,uuid,jsonb,text,numeric,numeric,text) TO authenticated;

REVOKE ALL ON FUNCTION public.kkmp_pos_expense_v1(uuid,uuid,numeric,text) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.kkmp_pos_expense_v1(uuid,uuid,numeric,text) TO authenticated;

REVOKE ALL ON FUNCTION public.kkmp_pos_close_v1(uuid,numeric,text) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.kkmp_pos_close_v1(uuid,numeric,text) TO authenticated;

REVOKE ALL ON FUNCTION public.kkmp_pos_receipt_v1(uuid) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.kkmp_pos_receipt_v1(uuid) TO authenticated;

REVOKE ALL ON FUNCTION public.kkmp_pos_report_v1(uuid,date,date) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.kkmp_pos_report_v1(uuid,date,date) TO authenticated;

-- 005_finance_reconciliation.sql

CREATE FUNCTION public.kkmp_finance_reconciliation_v1(p_store_id uuid,p_from date,p_to date) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog,public AS $$
DECLARE lo timestamptz; hi timestamptz;
BEGIN
 PERFORM kkmp_pos.require_manager(p_store_id);
 IF p_from IS NULL OR p_to IS NULL OR p_to<p_from OR p_to-p_from>366 THEN RAISE EXCEPTION 'Invalid report period'; END IF;
 lo:=p_from::timestamp AT TIME ZONE 'Asia/Jakarta';hi:=(p_to+1)::timestamp AT TIME ZONE 'Asia/Jakarta';
 RETURN jsonb_build_object(
 'pos',public.kkmp_pos_report_v1(p_store_id,p_from,p_to)-'journal'-'closed_shifts',
 'online_payments',coalesce((SELECT jsonb_agg(to_jsonb(t)) FROM (SELECT pay.method,count(*) AS payment_count,coalesce(sum(pay.amount),0) AS amount FROM public.payments pay JOIN public.orders o ON o.id=pay.order_id WHERE o.store_id=p_store_id AND pay.paid_at>=lo AND pay.paid_at<hi AND pay.status IN ('paid','refunded','partially_refunded') GROUP BY pay.method)t),'[]'::jsonb),
 'online_refunds',coalesce((SELECT sum(r.amount) FROM public.refunds r JOIN public.orders o ON o.id=r.order_id WHERE o.store_id=p_store_id AND r.status='completed' AND r.completed_at>=lo AND r.completed_at<hi),0),
 'online_orders',coalesce((SELECT jsonb_agg(to_jsonb(t)) FROM (SELECT status,payment_status,count(*) AS order_count,sum(total_amount) AS amount FROM public.orders WHERE store_id=p_store_id AND created_at>=lo AND created_at<hi GROUP BY status,payment_status ORDER BY status,payment_status)t),'[]'::jsonb),
 'exceptions',jsonb_build_object(
 'paid_order_without_paid_timestamp',(SELECT count(*) FROM public.orders o WHERE o.store_id=p_store_id AND o.payment_status IN ('paid','refunded','partially_refunded') AND NOT EXISTS(SELECT 1 FROM public.payments pay WHERE pay.order_id=o.id AND pay.paid_at IS NOT NULL)),
 'refunded_order_without_completed_refund',(SELECT count(*) FROM public.orders o WHERE o.store_id=p_store_id AND o.payment_status IN ('refunded','partially_refunded') AND NOT EXISTS(SELECT 1 FROM public.refunds r WHERE r.order_id=o.id AND r.status='completed')),
 'multiple_paid_payment_records',(SELECT count(*) FROM (SELECT pay.order_id FROM public.payments pay JOIN public.orders o ON o.id=pay.order_id WHERE o.store_id=p_store_id AND pay.paid_at IS NOT NULL GROUP BY pay.order_id HAVING count(*)>1)t),
 'online_items_without_historical_hpp',(SELECT count(*) FROM public.order_items i JOIN public.orders o ON o.id=i.order_id WHERE o.store_id=p_store_id AND o.created_at>=lo AND o.created_at<hi)
 ));
END $$;

REVOKE ALL ON FUNCTION public.kkmp_finance_reconciliation_v1(uuid,date,date) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.kkmp_finance_reconciliation_v1(uuid,date,date) TO authenticated;

-- 006_cms_public_catalog.sql

CREATE SCHEMA kkmp_cms;

REVOKE ALL ON SCHEMA kkmp_cms FROM PUBLIC,anon,authenticated;

CREATE TABLE kkmp_cms.revisions(id uuid PRIMARY KEY DEFAULT gen_random_uuid(),content jsonb NOT NULL,author_id uuid NOT NULL REFERENCES auth.users(id),created_at timestamptz NOT NULL DEFAULT now());

CREATE TABLE kkmp_cms.publication(singleton boolean PRIMARY KEY DEFAULT true CHECK(singleton),revision_id uuid NOT NULL REFERENCES kkmp_cms.revisions(id),published_at timestamptz NOT NULL DEFAULT now(),published_by uuid NOT NULL REFERENCES auth.users(id));

ALTER TABLE kkmp_cms.revisions ENABLE ROW LEVEL SECURITY;

ALTER TABLE kkmp_cms.publication ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON ALL TABLES IN SCHEMA kkmp_cms FROM PUBLIC,anon,authenticated;

CREATE FUNCTION kkmp_cms.clean(p_content jsonb) RETURNS jsonb LANGUAGE plpgsql IMMUTABLE SET search_path=pg_catalog,public AS $$ DECLARE k text;result jsonb:='{}';v text;BEGIN IF jsonb_typeof(p_content) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'Invalid content';END IF;FOREACH k IN ARRAY ARRAY['eyebrow','title','description','about','vision','mission','services','contact','hours'] LOOP IF jsonb_typeof(p_content->k) IS DISTINCT FROM 'string' THEN RAISE EXCEPTION 'Missing field %',k; END IF;v:=trim(p_content->>k);IF length(v)<1 OR length(v)>2000 THEN RAISE EXCEPTION 'Invalid field %',k;END IF;result:=result||jsonb_build_object(k,v);END LOOP;RETURN result;END $$;

CREATE FUNCTION kkmp_cms.require_editor() RETURNS void LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog,public AS $$ BEGIN IF auth.role() IS DISTINCT FROM 'authenticated' OR auth.uid() IS NULL OR NOT coalesce(public.is_platform_super_admin(),false) THEN RAISE EXCEPTION 'CMS access denied' USING ERRCODE='42501';END IF;END $$;

CREATE FUNCTION public.kkmp_cms_save_v1(p_content jsonb) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$ DECLARE v jsonb;rid uuid;BEGIN PERFORM kkmp_cms.require_editor();v:=kkmp_cms.clean(p_content);INSERT INTO kkmp_cms.revisions(content,author_id) VALUES(v,auth.uid()) RETURNING id INTO rid;INSERT INTO public.app_settings(key,value,is_public,updated_by,updated_at) VALUES('kkmp_web_landing_v1',v,false,auth.uid(),now()) ON CONFLICT(key) DO UPDATE SET value=excluded.value,is_public=false,updated_by=excluded.updated_by,updated_at=excluded.updated_at;INSERT INTO public.audit_logs(actor_id,action,entity_type,entity_id) VALUES(auth.uid(),'cms_draft_saved','cms_revision',rid::text);RETURN rid;END $$;

CREATE FUNCTION public.kkmp_cms_admin_v1() RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog,public AS $$ BEGIN PERFORM kkmp_cms.require_editor();RETURN jsonb_build_object('published',(SELECT to_jsonb(p) FROM kkmp_cms.publication p),'revisions',coalesce((SELECT jsonb_agg(to_jsonb(t)) FROM(SELECT id,created_at,content->>'title' AS title FROM kkmp_cms.revisions ORDER BY created_at DESC,id LIMIT 20)t),'[]'::jsonb));END $$;

CREATE FUNCTION public.kkmp_cms_publish_v1(p_revision_id uuid) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$ BEGIN PERFORM kkmp_cms.require_editor();IF NOT EXISTS(SELECT 1 FROM kkmp_cms.revisions WHERE id=p_revision_id) THEN RAISE EXCEPTION 'Revision not found';END IF;INSERT INTO kkmp_cms.publication(singleton,revision_id,published_by) VALUES(true,p_revision_id,auth.uid()) ON CONFLICT(singleton) DO UPDATE SET revision_id=excluded.revision_id,published_at=now(),published_by=excluded.published_by;INSERT INTO public.audit_logs(actor_id,action,entity_type,entity_id) VALUES(auth.uid(),'cms_published','cms_revision',p_revision_id::text);END $$;

CREATE FUNCTION public.kkmp_cms_unpublish_v1() RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$ DECLARE rid uuid;BEGIN PERFORM kkmp_cms.require_editor();DELETE FROM kkmp_cms.publication WHERE singleton RETURNING revision_id INTO rid;IF rid IS NOT NULL THEN INSERT INTO public.audit_logs(actor_id,action,entity_type,entity_id) VALUES(auth.uid(),'cms_unpublished','cms_revision',rid::text);END IF;END $$;

CREATE FUNCTION public.kkmp_cms_public_v1() RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog,public AS $$ SELECT kkmp_cms.clean(r.content) FROM kkmp_cms.publication p JOIN kkmp_cms.revisions r ON r.id=p.revision_id WHERE p.singleton $$;

REVOKE ALL ON ALL FUNCTIONS IN SCHEMA kkmp_cms FROM PUBLIC,anon,authenticated;

REVOKE ALL ON FUNCTION public.kkmp_cms_save_v1(jsonb) FROM PUBLIC,anon;

GRANT EXECUTE ON FUNCTION public.kkmp_cms_save_v1(jsonb) TO authenticated;

REVOKE ALL ON FUNCTION public.kkmp_cms_admin_v1() FROM PUBLIC,anon;

GRANT EXECUTE ON FUNCTION public.kkmp_cms_admin_v1() TO authenticated;

REVOKE ALL ON FUNCTION public.kkmp_cms_publish_v1(uuid) FROM PUBLIC,anon;

GRANT EXECUTE ON FUNCTION public.kkmp_cms_publish_v1(uuid) TO authenticated;

REVOKE ALL ON FUNCTION public.kkmp_cms_unpublish_v1() FROM PUBLIC,anon;

GRANT EXECUTE ON FUNCTION public.kkmp_cms_unpublish_v1() TO authenticated;

REVOKE ALL ON FUNCTION public.kkmp_cms_public_v1() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION public.kkmp_cms_public_v1() TO anon,authenticated;

-- 007_private_cost_and_draft.sql

DO $$ BEGIN IF EXISTS(SELECT 1 FROM public.products WHERE cost_price IS NOT NULL) THEN RAISE EXCEPTION 'Existing legacy HPP must be migrated by approved reconciliation before this release';END IF;IF EXISTS(SELECT 1 FROM public.app_settings WHERE key='kkmp_web_landing_v1' AND is_public) THEN RAISE EXCEPTION 'Existing draft is public; review publication before migration';END IF;END $$;

CREATE TABLE kkmp_pos.product_costs(product_id uuid PRIMARY KEY REFERENCES public.products(id),unit_cost numeric(18,2) NOT NULL CHECK(unit_cost>=0),updated_by uuid NOT NULL REFERENCES auth.users(id),updated_at timestamptz NOT NULL DEFAULT now());

CREATE TABLE kkmp_pos.cost_audit(id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,product_id uuid NOT NULL,store_id uuid NOT NULL,actor_id uuid NOT NULL,old_cost numeric(18,2),new_cost numeric(18,2) NOT NULL,created_at timestamptz NOT NULL DEFAULT now());

ALTER TABLE kkmp_pos.product_costs ENABLE ROW LEVEL SECURITY;

ALTER TABLE kkmp_pos.cost_audit ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON kkmp_pos.product_costs,kkmp_pos.cost_audit FROM PUBLIC,anon,authenticated;

ALTER TABLE public.products ADD CONSTRAINT kkmp_no_legacy_public_cost CHECK(cost_price IS NULL);

CREATE POLICY kkmp_web_landing_authenticated_read ON public.app_settings
  FOR SELECT TO authenticated
  USING (key = 'kkmp_web_landing_v1' AND public.is_platform_super_admin());

CREATE OR REPLACE FUNCTION public.kkmp_pos_catalog_v1(p_store_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'public'
AS $function$ DECLARE result jsonb; BEGIN PERFORM kkmp_pos.require_staff(p_store_id); SELECT coalesce(jsonb_agg(to_jsonb(t)),'[]'::jsonb) INTO result FROM (SELECT i.id AS inventory_id,p.id AS product_id,p.name AS product_name,v.name AS variant_name,coalesce(v.sku,p.sku) AS sku,coalesce(v.barcode,p.barcode) AS barcode,coalesce(v.price_override,p.price) AS price,i.available_qty,pc.unit_cost IS NOT NULL AS has_cost,CASE WHEN kkmp_pos.manager(p_store_id) THEN pc.unit_cost END AS cost_price FROM public.inventory i JOIN public.products p ON p.id=i.product_id LEFT JOIN kkmp_pos.product_costs pc ON pc.product_id=p.id LEFT JOIN public.product_variants v ON v.id=i.variant_id AND v.product_id=p.id WHERE p.store_id=p_store_id AND p.status='active' AND (i.variant_id IS NULL OR v.is_active) AND (i.variant_id IS NOT NULL OR NOT EXISTS(SELECT 1 FROM public.product_variants vv WHERE vv.product_id=p.id AND vv.is_active)) ORDER BY p.name,i.id LIMIT 500) t; RETURN result; END $function$;

CREATE OR REPLACE FUNCTION public.kkmp_pos_sale_v1(p_shift_id uuid, p_request_id uuid, p_items jsonb, p_method text, p_tendered numeric, p_expected_total numeric, p_reference text DEFAULT NULL::text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'public'
AS $function$ DECLARE sh kkmp_pos.shifts%rowtype; sale_id uuid; x record; line record; total numeric:=0; cost numeric:=0; snapshot jsonb:='[]'::jsonb; BEGIN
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
  SELECT i.id AS inv_id,i.product_id,i.variant_id,i.available_qty,p.name AS product_name,pc.unit_cost AS cost_price,coalesce(v.price_override,p.price) AS price,v.name AS variant_name INTO line FROM public.inventory i JOIN public.products p ON p.id=i.product_id LEFT JOIN kkmp_pos.product_costs pc ON pc.product_id=p.id LEFT JOIN public.product_variants v ON v.id=i.variant_id AND v.product_id=p.id WHERE i.id=x.inv_id AND p.store_id=sh.store_id AND p.status='active' AND (i.variant_id IS NULL OR v.is_active) AND (i.variant_id IS NOT NULL OR NOT EXISTS(SELECT 1 FROM public.product_variants vv WHERE vv.product_id=p.id AND vv.is_active)) FOR UPDATE OF i;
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
 RETURN sale_id; END $function$;

CREATE OR REPLACE FUNCTION public.kkmp_pos_set_cost_v1(p_store_id uuid,p_product_id uuid,p_cost numeric) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$ DECLARE old_cost numeric;BEGIN PERFORM kkmp_pos.require_manager(p_store_id);IF p_cost IS NULL OR p_cost<0 OR p_cost>1000000000 OR round(p_cost,2)<>p_cost THEN RAISE EXCEPTION 'Invalid cost';END IF;PERFORM 1 FROM public.products WHERE id=p_product_id AND store_id=p_store_id FOR UPDATE;IF NOT FOUND THEN RAISE EXCEPTION 'Product not found';END IF;SELECT unit_cost INTO old_cost FROM kkmp_pos.product_costs WHERE product_id=p_product_id;INSERT INTO kkmp_pos.product_costs(product_id,unit_cost,updated_by) VALUES(p_product_id,p_cost,auth.uid()) ON CONFLICT(product_id) DO UPDATE SET unit_cost=excluded.unit_cost,updated_by=excluded.updated_by,updated_at=now();INSERT INTO kkmp_pos.cost_audit(product_id,store_id,actor_id,old_cost,new_cost) VALUES(p_product_id,p_store_id,auth.uid(),old_cost,p_cost);INSERT INTO public.audit_logs(store_id,actor_id,action,entity_type,entity_id) VALUES(p_store_id,auth.uid(),'pos_cost_set','product',p_product_id::text);END $$;

CREATE FUNCTION public.kkmp_warehouse_products_v1(p_store_id uuid) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog,public AS $$ DECLARE result jsonb;BEGIN PERFORM kkmp_pos.require_staff(p_store_id);SELECT coalesce(jsonb_agg(to_jsonb(t)),'[]'::jsonb) INTO result FROM(SELECT p.id,p.name,p.sku,CASE WHEN kkmp_pos.manager(p_store_id) THEN pc.unit_cost END AS cost_price,coalesce((SELECT jsonb_agg(jsonb_build_object('id',v.id,'name',v.name,'sku',v.sku) ORDER BY v.sort_order,v.id) FROM public.product_variants v WHERE v.product_id=p.id AND v.is_active),'[]'::jsonb) AS product_variants FROM public.products p LEFT JOIN kkmp_pos.product_costs pc ON pc.product_id=p.id WHERE p.store_id=p_store_id AND p.status<>'archived' ORDER BY p.name,p.id LIMIT 1000)t;RETURN result;END $$;

REVOKE ALL ON FUNCTION public.kkmp_warehouse_products_v1(uuid) FROM PUBLIC,anon;

GRANT EXECUTE ON FUNCTION public.kkmp_warehouse_products_v1(uuid) TO authenticated;

-- 008_unified_journal.sql

CREATE SCHEMA kkmp_finance;

REVOKE ALL ON SCHEMA kkmp_finance FROM PUBLIC,anon,authenticated;

CREATE TABLE kkmp_finance.postings(id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,store_id uuid NOT NULL,origin text NOT NULL CHECK(origin IN ('pos','marketplace','procurement','inventory')),source_id uuid NOT NULL,event_type text NOT NULL,line_key text NOT NULL,posted_at timestamptz NOT NULL,debit text NOT NULL,credit text NOT NULL,amount numeric(18,2) NOT NULL CHECK(amount>0),created_at timestamptz NOT NULL DEFAULT now(),CHECK(debit<>credit),UNIQUE(origin,source_id,event_type,line_key));

CREATE INDEX kkmp_finance_store_period ON kkmp_finance.postings(store_id,posted_at,id);

CREATE TABLE kkmp_finance.online_orders(order_id uuid PRIMARY KEY,store_id uuid NOT NULL,opened_at timestamptz NOT NULL,recognized_at timestamptz,paid_at timestamptz,paid_amount numeric(18,2),payment_id uuid);

CREATE TABLE kkmp_finance.item_cost_snapshots(item_id uuid PRIMARY KEY,order_id uuid NOT NULL,quantity integer NOT NULL CHECK(quantity>0),unit_cost numeric(18,2) CHECK(unit_cost>=0),captured_at timestamptz NOT NULL DEFAULT now());

CREATE INDEX kkmp_finance_snapshots_order ON kkmp_finance.item_cost_snapshots(order_id);

CREATE TABLE kkmp_finance.issues(id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,store_id uuid NOT NULL,origin text NOT NULL,source_id uuid NOT NULL,code text NOT NULL,detail text NOT NULL,created_at timestamptz NOT NULL DEFAULT now(),UNIQUE(origin,source_id,code));

ALTER TABLE kkmp_finance.postings ENABLE ROW LEVEL SECURITY;

ALTER TABLE kkmp_finance.online_orders ENABLE ROW LEVEL SECURITY;

ALTER TABLE kkmp_finance.item_cost_snapshots ENABLE ROW LEVEL SECURITY;

ALTER TABLE kkmp_finance.issues ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON ALL TABLES IN SCHEMA kkmp_finance FROM PUBLIC,anon,authenticated;

CREATE FUNCTION kkmp_finance.issue(s uuid,o text,x uuid,c text,d text) RETURNS void LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog,public AS $$ INSERT INTO kkmp_finance.issues(store_id,origin,source_id,code,detail) VALUES(s,o,x,c,d) ON CONFLICT(origin,source_id,code) DO NOTHING $$;

CREATE FUNCTION kkmp_finance.post_pair(s uuid,o text,x uuid,e text,l text,at timestamptz,d text,c text,a numeric) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$ BEGIN IF a=0 THEN RETURN;END IF;IF a IS NULL OR a<0 OR a<>round(a,2) OR a>9999999999999999.99 THEN RAISE EXCEPTION 'Invalid posting amount';END IF;INSERT INTO kkmp_finance.postings(store_id,origin,source_id,event_type,line_key,posted_at,debit,credit,amount) VALUES(s,o,x,e,l,at,d,c,a) ON CONFLICT(origin,source_id,event_type,line_key) DO NOTHING;IF NOT EXISTS(SELECT 1 FROM kkmp_finance.postings WHERE origin=o AND source_id=x AND event_type=e AND line_key=l AND store_id=s AND debit=d AND credit=c AND amount=a) THEN RAISE EXCEPTION 'Conflicting posting replay';END IF;END $$;

CREATE FUNCTION kkmp_finance.mirror_pos() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$ BEGIN PERFORM kkmp_finance.post_pair(NEW.store_id,'pos',NEW.source_id,NEW.source_type,NEW.id::text,NEW.posted_at,NEW.debit,NEW.credit,NEW.amount);RETURN NEW;END $$;

INSERT INTO kkmp_finance.postings(store_id,origin,source_id,event_type,line_key,posted_at,debit,credit,amount) SELECT store_id,'pos',source_id,source_type,id::text,posted_at,debit,credit,amount FROM kkmp_pos.journal ON CONFLICT(origin,source_id,event_type,line_key) DO NOTHING;

CREATE TRIGGER kkmp_finance_mirror_pos AFTER INSERT ON kkmp_pos.journal FOR EACH ROW EXECUTE FUNCTION kkmp_finance.mirror_pos();

CREATE FUNCTION kkmp_finance.track_order() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$ BEGIN INSERT INTO kkmp_finance.online_orders(order_id,store_id,opened_at) VALUES(NEW.id,NEW.store_id,NEW.created_at) ON CONFLICT(order_id) DO NOTHING;RETURN NEW;END $$;

CREATE TRIGGER kkmp_finance_track_order AFTER INSERT ON public.orders FOR EACH ROW EXECUTE FUNCTION kkmp_finance.track_order();

CREATE FUNCTION kkmp_finance.snapshot_item() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$ DECLARE c numeric;BEGIN IF EXISTS(SELECT 1 FROM kkmp_finance.online_orders WHERE order_id=NEW.order_id) THEN SELECT unit_cost INTO c FROM kkmp_pos.product_costs WHERE product_id=NEW.product_id;INSERT INTO kkmp_finance.item_cost_snapshots(item_id,order_id,quantity,unit_cost) VALUES(NEW.id,NEW.order_id,NEW.quantity,c) ON CONFLICT(item_id) DO NOTHING;END IF;RETURN NEW;END $$;

CREATE TRIGGER kkmp_finance_snapshot_item AFTER INSERT ON public.order_items FOR EACH ROW EXECUTE FUNCTION kkmp_finance.snapshot_item();

CREATE FUNCTION kkmp_finance.payment_event() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
DECLARE tr kkmp_finance.online_orders%rowtype;o public.orders%rowtype;credit_account text;
BEGIN
 IF NEW.status IS DISTINCT FROM 'paid' THEN RETURN NEW;END IF;
 SELECT * INTO o FROM public.orders WHERE id=NEW.order_id;
 IF o.id IS NULL THEN RETURN NEW;END IF;
 SELECT * INTO tr FROM kkmp_finance.online_orders WHERE order_id=o.id FOR UPDATE;
 IF tr.order_id IS NULL THEN PERFORM kkmp_finance.issue(o.store_id,'marketplace',o.id,'legacy_payment_unposted','Payment relates to an order created before ledger cutover; reconcile manually.');RETURN NEW;END IF;
 IF tr.paid_at IS NOT NULL THEN IF tr.payment_id IS DISTINCT FROM NEW.id OR tr.paid_amount IS DISTINCT FROM NEW.amount THEN PERFORM kkmp_finance.issue(o.store_id,'marketplace',o.id,'payment_changed_after_posting','Payment changed after initial posting; correction required.');END IF;RETURN NEW;END IF;
 IF NEW.paid_at IS NULL OR NEW.amount IS NULL OR NEW.amount<>o.total_amount OR NEW.amount<0 OR NEW.amount<>round(NEW.amount,2) OR NEW.amount>9999999999999999.99 OR NEW.method IS DISTINCT FROM o.payment_method OR NEW.method NOT IN ('cod','manual_transfer') THEN PERFORM kkmp_finance.issue(o.store_id,'marketplace',o.id,'payment_mismatch','Recorded payment amount, method or timestamp requires review.');RETURN NEW;END IF;
 credit_account:=CASE WHEN tr.recognized_at IS NULL THEN 'customer_advance' ELSE 'accounts_receivable' END;
 PERFORM kkmp_finance.post_pair(o.store_id,'marketplace',NEW.id,'payment','receipt',NEW.paid_at,CASE WHEN NEW.method='cod' THEN 'cod_clearing' ELSE 'noncash_clearing' END,credit_account,NEW.amount);
 UPDATE kkmp_finance.online_orders SET paid_at=NEW.paid_at,paid_amount=NEW.amount,payment_id=NEW.id WHERE order_id=o.id;
 RETURN NEW;
END $$;

CREATE TRIGGER kkmp_finance_payment_event AFTER INSERT OR UPDATE OF status,paid_at,amount,method ON public.payments FOR EACH ROW EXECUTE FUNCTION kkmp_finance.payment_event();

CREATE FUNCTION kkmp_finance.completion_event() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
DECLARE tr kkmp_finance.online_orders%rowtype;goods numeric;cost numeric;n integer;missing integer;debit_account text;
BEGIN
 IF NEW.status='refunded' AND NOT EXISTS(SELECT 1 FROM public.refunds WHERE order_id=NEW.id AND status='completed') THEN PERFORM kkmp_finance.issue(NEW.store_id,'marketplace',NEW.id,'refund_without_record','Refunded order has no completed refund record.');END IF;
 IF NEW.status IS DISTINCT FROM 'completed' THEN RETURN NEW;END IF;
 SELECT * INTO tr FROM kkmp_finance.online_orders WHERE order_id=NEW.id FOR UPDATE;
 IF tr.order_id IS NULL THEN PERFORM kkmp_finance.issue(NEW.store_id,'marketplace',NEW.id,'legacy_completion_unposted','Order created before ledger cutover; reconcile historical costs and revenue.');RETURN NEW;END IF;
 IF tr.recognized_at IS NOT NULL THEN RETURN NEW;END IF;
 goods:=NEW.subtotal-NEW.discount_amount;
 IF goods<0 OR goods+NEW.shipping_cost<>NEW.total_amount OR goods<>round(goods,2) OR NEW.shipping_cost<>round(NEW.shipping_cost,2) OR NEW.total_amount>9999999999999999.99 THEN PERFORM kkmp_finance.issue(NEW.store_id,'marketplace',NEW.id,'order_totals_mismatch','Order totals or precision require review.');RETURN NEW;END IF;
 debit_account:=CASE WHEN tr.paid_amount=NEW.total_amount THEN 'customer_advance' ELSE 'accounts_receivable' END;
 PERFORM kkmp_finance.post_pair(NEW.store_id,'marketplace',NEW.id,'completion','goods',now(),debit_account,'sales',goods);
 PERFORM kkmp_finance.post_pair(NEW.store_id,'marketplace',NEW.id,'completion','shipping',now(),debit_account,'shipping_income',NEW.shipping_cost);
 SELECT count(*),count(*) FILTER(WHERE s.item_id IS NULL OR s.unit_cost IS NULL OR s.quantity<>i.quantity),sum(s.unit_cost*i.quantity) INTO n,missing,cost FROM public.order_items i LEFT JOIN kkmp_finance.item_cost_snapshots s ON s.item_id=i.id AND s.order_id=i.order_id WHERE i.order_id=NEW.id;
 IF n=0 OR missing>0 OR cost IS NULL OR cost>9999999999999999.99 THEN PERFORM kkmp_finance.issue(NEW.store_id,'marketplace',NEW.id,'missing_historical_hpp','Do not publish margin until historical HPP is resolved.');ELSE PERFORM kkmp_finance.post_pair(NEW.store_id,'marketplace',NEW.id,'completion','cogs',now(),'cogs','inventory',cost);END IF;
 UPDATE kkmp_finance.online_orders SET recognized_at=now() WHERE order_id=NEW.id;RETURN NEW;
END $$;

CREATE TRIGGER kkmp_finance_completion_event AFTER UPDATE OF status ON public.orders FOR EACH ROW WHEN(OLD.status IS DISTINCT FROM NEW.status) EXECUTE FUNCTION kkmp_finance.completion_event();

CREATE FUNCTION kkmp_finance.refund_event() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$ DECLARE s uuid;BEGIN IF NEW.status='completed' THEN SELECT store_id INTO s FROM public.orders WHERE id=NEW.order_id;IF s IS NOT NULL THEN PERFORM kkmp_finance.issue(s,'marketplace',NEW.id,'refund_review_required','Validate actual refund and returned quantities before posting reversal.');END IF;END IF;RETURN NEW;END $$;

CREATE TRIGGER kkmp_finance_refund_event AFTER INSERT OR UPDATE OF status,amount,completed_at ON public.refunds FOR EACH ROW EXECUTE FUNCTION kkmp_finance.refund_event();

CREATE OR REPLACE FUNCTION public.receive_purchase_order(p_purchase_order_id uuid, p_receipts jsonb)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  po public.purchase_orders%rowtype;
  x jsonb;
  item public.purchase_order_items%rowtype;
  v_qty integer;
  v_inv public.inventory%rowtype;
  v_all_received boolean;
  v_movement_id uuid;
begin
  select * into po from public.purchase_orders where id=p_purchase_order_id for update;
  if po.id is null or not public.is_store_staff(po.store_id) then raise exception 'Not authorized'; end if;
  if po.status not in ('ordered','partial','draft') then raise exception 'Purchase order cannot be received'; end if;
  if p_receipts is null or jsonb_array_length(p_receipts)=0 then raise exception 'No receipt quantities'; end if;

  for x in select * from jsonb_array_elements(p_receipts) loop
    select * into item
      from public.purchase_order_items
      where id=(x->>'item_id')::uuid and purchase_order_id=po.id
      for update;
    if item.id is null then raise exception 'Invalid purchase order item'; end if;

    v_qty:=(x->>'quantity')::integer;
    if v_qty<1 or item.received_quantity+v_qty>item.quantity then raise exception 'Invalid received quantity'; end if;

    select * into v_inv
      from public.inventory
      where product_id=item.product_id
        and ((item.variant_id is null and variant_id is null) or variant_id=item.variant_id)
      for update;
    if v_inv.id is null then
      insert into public.inventory(product_id,variant_id,available_qty,reserved_qty)
      values(item.product_id,item.variant_id,0,0)
      returning * into v_inv;
    end if;

    update public.inventory
      set available_qty=available_qty+v_qty,updated_at=now()
      where id=v_inv.id;
    update public.purchase_order_items
      set received_quantity=received_quantity+v_qty
      where id=item.id;

    insert into public.inventory_movements(
      store_id,product_id,variant_id,movement_type,quantity,note,reference_id,actor_id
    ) values(
      po.store_id,item.product_id,item.variant_id,'purchase',v_qty,
      'Purchase order receipt',po.id,auth.uid()
    ) RETURNING id INTO v_movement_id;
    IF item.unit_cost*v_qty=round(item.unit_cost*v_qty,2) AND item.unit_cost*v_qty<=9999999999999999.99 THEN
      PERFORM kkmp_finance.post_pair(po.store_id,'procurement',v_movement_id,'receipt','inventory',now(),'inventory','goods_received_not_invoiced',item.unit_cost*v_qty);
    ELSE
      PERFORM kkmp_finance.issue(po.store_id,'procurement',v_movement_id,'receipt_cost_invalid','Receipt cost precision or size requires review.');
    END IF;
  end loop;

  select not exists(
    select 1 from public.purchase_order_items
    where purchase_order_id=po.id and received_quantity<quantity
  ) into v_all_received;

  update public.purchase_orders
    set status=case when v_all_received then 'received' else 'partial' end,
        updated_at=now()
    where id=po.id;

  insert into public.audit_logs(store_id,actor_id,action,entity_type,entity_id,new_value)
  values(po.store_id,auth.uid(),'purchase_order_received','purchase_order',po.id::text,
         jsonb_build_object('completed',v_all_received));
end;
$function$;

CREATE FUNCTION public.kkmp_finance_journal_v1(p_store_id uuid,p_from date,p_to date) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog,public AS $$ DECLARE lo timestamptz;hi timestamptz;BEGIN PERFORM kkmp_pos.require_manager(p_store_id);IF p_from IS NULL OR p_to IS NULL OR p_to<p_from OR p_to-p_from>366 THEN RAISE EXCEPTION 'Invalid report period';END IF;lo:=p_from::timestamp AT TIME ZONE 'Asia/Jakarta';hi:=(p_to+1)::timestamp AT TIME ZONE 'Asia/Jakarta';RETURN jsonb_build_object(
'count',(SELECT count(*) FROM kkmp_finance.postings WHERE store_id=p_store_id AND posted_at>=lo AND posted_at<hi),
'debit_total',coalesce((SELECT sum(amount) FROM kkmp_finance.postings WHERE store_id=p_store_id AND posted_at>=lo AND posted_at<hi),0),
'credit_total',coalesce((SELECT sum(amount) FROM kkmp_finance.postings WHERE store_id=p_store_id AND posted_at>=lo AND posted_at<hi),0),
'accounts',coalesce((SELECT jsonb_agg(to_jsonb(t)) FROM(SELECT account,sum(debit) debit,sum(credit) credit FROM(SELECT debit account,amount debit,0::numeric credit FROM kkmp_finance.postings WHERE store_id=p_store_id AND posted_at>=lo AND posted_at<hi UNION ALL SELECT credit account,0::numeric debit,amount credit FROM kkmp_finance.postings WHERE store_id=p_store_id AND posted_at>=lo AND posted_at<hi) x GROUP BY account ORDER BY account)t),'[]'::jsonb),
'journal',coalesce((SELECT jsonb_agg(to_jsonb(t)) FROM(SELECT id,origin,source_id,event_type,posted_at,debit,credit,amount FROM kkmp_finance.postings WHERE store_id=p_store_id AND posted_at>=lo AND posted_at<hi ORDER BY posted_at DESC,id DESC LIMIT 500)t),'[]'::jsonb),
'issues',coalesce((SELECT jsonb_agg(to_jsonb(t)) FROM(SELECT id,origin,source_id,code,detail,created_at FROM kkmp_finance.issues WHERE store_id=p_store_id ORDER BY created_at DESC,id DESC LIMIT 100)t),'[]'::jsonb),
'issue_count',(SELECT count(*) FROM kkmp_finance.issues WHERE store_id=p_store_id),
'legacy_orders',(SELECT count(*) FROM public.orders o WHERE o.store_id=p_store_id AND NOT EXISTS(SELECT 1 FROM kkmp_finance.online_orders tr WHERE tr.order_id=o.id))
);END $$;

REVOKE ALL ON ALL FUNCTIONS IN SCHEMA kkmp_finance FROM PUBLIC,anon,authenticated;

REVOKE ALL ON FUNCTION public.kkmp_finance_journal_v1(uuid,date,date) FROM PUBLIC,anon;

GRANT EXECUTE ON FUNCTION public.kkmp_finance_journal_v1(uuid,date,date) TO authenticated;

-- 010_operations_workflows.sql

CREATE SCHEMA kkmp_ops;

REVOKE ALL ON SCHEMA kkmp_ops FROM PUBLIC,anon,authenticated;

CREATE TABLE kkmp_ops.requests(actor_id uuid NOT NULL,request_id uuid NOT NULL,action text NOT NULL,payload jsonb NOT NULL,result_id uuid NOT NULL,created_at timestamptz NOT NULL DEFAULT now(),PRIMARY KEY(actor_id,request_id,action));

CREATE TABLE kkmp_ops.stocktake_baselines(item_id uuid PRIMARY KEY REFERENCES public.stocktake_items(id),inventory_id uuid NOT NULL,available integer NOT NULL,reserved integer NOT NULL);

ALTER TABLE kkmp_ops.requests ENABLE ROW LEVEL SECURITY;

ALTER TABLE kkmp_ops.stocktake_baselines ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON ALL TABLES IN SCHEMA kkmp_ops FROM PUBLIC,anon,authenticated;

CREATE FUNCTION kkmp_ops.retry(p_request uuid,p_action text,p_payload jsonb) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$ DECLARE r kkmp_ops.requests%rowtype;BEGIN IF auth.uid() IS NULL OR auth.role() IS DISTINCT FROM 'authenticated' OR p_request IS NULL THEN RAISE EXCEPTION 'Request required';END IF;PERFORM pg_advisory_xact_lock(hashtextextended(auth.uid()::text||':'||p_request::text||':'||p_action,0));SELECT * INTO r FROM kkmp_ops.requests WHERE actor_id=auth.uid() AND request_id=p_request AND action=p_action;IF r.result_id IS NOT NULL AND r.payload IS DISTINCT FROM p_payload THEN RAISE EXCEPTION 'Conflicting request replay';END IF;RETURN r.result_id;END $$;

CREATE FUNCTION kkmp_ops.remember(p_request uuid,p_action text,p_payload jsonb,p_result uuid) RETURNS void LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog,public AS $$ INSERT INTO kkmp_ops.requests(actor_id,request_id,action,payload,result_id) VALUES(auth.uid(),p_request,p_action,p_payload,p_result) $$;

CREATE FUNCTION public.kkmp_po_create_v1(p_store_id uuid,p_request_id uuid,p_supplier_id uuid,p_notes text DEFAULT NULL,p_expected_at timestamptz DEFAULT NULL) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$ DECLARE rid uuid;payload jsonb;BEGIN PERFORM kkmp_pos.require_staff(p_store_id);payload:=jsonb_build_object('store',p_store_id,'supplier',p_supplier_id,'notes',left(p_notes,500),'expected',p_expected_at);rid:=kkmp_ops.retry(p_request_id,'po_create',payload);IF rid IS NOT NULL THEN RETURN rid;END IF;IF p_supplier_id IS NOT NULL AND NOT EXISTS(SELECT 1 FROM public.suppliers WHERE id=p_supplier_id AND store_id=p_store_id AND is_active) THEN RAISE EXCEPTION 'Supplier invalid';END IF;INSERT INTO public.purchase_orders(store_id,supplier_id,po_number,status,expected_at,notes,created_by) VALUES(p_store_id,p_supplier_id,'PO-'||upper(replace(p_request_id::text,'-','')),'draft',p_expected_at,left(p_notes,500),auth.uid()) RETURNING id INTO rid;PERFORM kkmp_ops.remember(p_request_id,'po_create',payload,rid);RETURN rid;END $$;

CREATE FUNCTION public.kkmp_po_add_item_v1(p_purchase_order_id uuid,p_request_id uuid,p_product_id uuid,p_variant_id uuid,p_quantity integer,p_unit_cost numeric) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$ DECLARE po public.purchase_orders%rowtype;rid uuid;payload jsonb;BEGIN SELECT * INTO po FROM public.purchase_orders WHERE id=p_purchase_order_id FOR UPDATE;IF po.id IS NULL THEN RAISE EXCEPTION 'PO not found';END IF;PERFORM kkmp_pos.require_staff(po.store_id);payload:=jsonb_build_object('po',po.id,'product',p_product_id,'variant',p_variant_id,'quantity',p_quantity,'cost',p_unit_cost);rid:=kkmp_ops.retry(p_request_id,'po_item',payload);IF rid IS NOT NULL THEN RETURN rid;END IF;IF po.status<>'draft' OR p_quantity IS NULL OR p_quantity<1 OR p_quantity>100000 OR p_unit_cost IS NULL OR p_unit_cost<0 OR p_unit_cost>1000000000 OR p_unit_cost<>round(p_unit_cost,2) THEN RAISE EXCEPTION 'Invalid draft item';END IF;rid:=public.add_purchase_order_item(po.id,p_product_id,p_variant_id,p_quantity,p_unit_cost);PERFORM kkmp_ops.remember(p_request_id,'po_item',payload,rid);RETURN rid;END $$;

CREATE FUNCTION public.kkmp_po_order_v1(p_purchase_order_id uuid) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$ DECLARE po public.purchase_orders%rowtype;BEGIN SELECT * INTO po FROM public.purchase_orders WHERE id=p_purchase_order_id FOR UPDATE;IF po.id IS NULL THEN RAISE EXCEPTION 'PO not found';END IF;PERFORM kkmp_pos.require_staff(po.store_id);IF po.status='ordered' THEN RETURN;END IF;IF po.status<>'draft' OR NOT EXISTS(SELECT 1 FROM public.purchase_order_items WHERE purchase_order_id=po.id) THEN RAISE EXCEPTION 'PO must contain items';END IF;UPDATE public.purchase_orders SET status='ordered',updated_at=now() WHERE id=po.id;INSERT INTO public.audit_logs(store_id,actor_id,action,entity_type,entity_id) VALUES(po.store_id,auth.uid(),'po_ordered','purchase_order',po.id::text);END $$;

CREATE FUNCTION public.kkmp_po_receive_v2(p_purchase_order_id uuid,p_request_id uuid,p_receipts jsonb) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$ DECLARE po public.purchase_orders%rowtype;rid uuid;payload jsonb;BEGIN SELECT * INTO po FROM public.purchase_orders WHERE id=p_purchase_order_id FOR UPDATE;IF po.id IS NULL THEN RAISE EXCEPTION 'PO not found';END IF;PERFORM kkmp_pos.require_staff(po.store_id);payload:=jsonb_build_object('po',po.id,'receipts',p_receipts);rid:=kkmp_ops.retry(p_request_id,'po_receive',payload);IF rid IS NOT NULL THEN RETURN rid;END IF;IF po.status NOT IN ('ordered','partial') OR jsonb_typeof(p_receipts) IS DISTINCT FROM 'array' THEN RAISE EXCEPTION 'PO not ready';END IF;IF jsonb_array_length(p_receipts)<1 OR jsonb_array_length(p_receipts)>100 OR (SELECT count(DISTINCT v->>'item_id') FROM jsonb_array_elements(p_receipts)v)<>jsonb_array_length(p_receipts) THEN RAISE EXCEPTION 'Invalid receipts';END IF;PERFORM public.receive_purchase_order(po.id,p_receipts);PERFORM kkmp_ops.remember(p_request_id,'po_receive',payload,po.id);RETURN po.id;END $$;

CREATE FUNCTION public.kkmp_stocktake_create_v2(p_store_id uuid,p_request_id uuid,p_notes text DEFAULT NULL) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$ DECLARE rid uuid;item uuid;x record;payload jsonb;BEGIN PERFORM kkmp_pos.require_staff(p_store_id);payload:=jsonb_build_object('store',p_store_id,'notes',left(p_notes,500));rid:=kkmp_ops.retry(p_request_id,'stocktake_create',payload);IF rid IS NOT NULL THEN RETURN rid;END IF;PERFORM pg_advisory_xact_lock(hashtextextended('stocktake:'||p_store_id::text,0));IF EXISTS(SELECT 1 FROM public.stocktakes WHERE store_id=p_store_id AND status='counting') THEN RAISE EXCEPTION 'A stocktake is already active';END IF;INSERT INTO public.stocktakes(store_id,status,notes,created_by) VALUES(p_store_id,'counting',left(p_notes,500),auth.uid()) RETURNING id INTO rid;FOR x IN SELECT i.id,i.product_id,i.variant_id,i.available_qty,i.reserved_qty FROM public.inventory i JOIN public.products p ON p.id=i.product_id WHERE p.store_id=p_store_id ORDER BY i.id FOR UPDATE OF i LOOP INSERT INTO public.stocktake_items(stocktake_id,product_id,variant_id,system_qty) VALUES(rid,x.product_id,x.variant_id,x.available_qty+x.reserved_qty) RETURNING id INTO item;INSERT INTO kkmp_ops.stocktake_baselines(item_id,inventory_id,available,reserved) VALUES(item,x.id,x.available_qty,x.reserved_qty);END LOOP;IF NOT FOUND THEN RAISE EXCEPTION 'No inventory for stocktake';END IF;PERFORM kkmp_ops.remember(p_request_id,'stocktake_create',payload,rid);RETURN rid;END $$;

CREATE FUNCTION public.kkmp_stocktake_count_v2(p_item_id uuid,p_counted_qty integer) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$ DECLARE st public.stocktakes%rowtype;sid uuid;BEGIN SELECT stocktake_id INTO sid FROM public.stocktake_items WHERE id=p_item_id;SELECT * INTO st FROM public.stocktakes WHERE id=sid FOR UPDATE;IF st.id IS NULL THEN RAISE EXCEPTION 'Stocktake not found';END IF;PERFORM kkmp_pos.require_staff(st.store_id);IF st.status<>'counting' OR NOT EXISTS(SELECT 1 FROM kkmp_ops.stocktake_baselines WHERE item_id=p_item_id) OR p_counted_qty IS NULL OR p_counted_qty<0 OR p_counted_qty>100000000 THEN RAISE EXCEPTION 'Invalid physical count';END IF;UPDATE public.stocktake_items SET counted_qty=p_counted_qty WHERE id=p_item_id;END $$;

CREATE FUNCTION public.kkmp_stocktake_cancel_v2(p_stocktake_id uuid,p_note text) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$ DECLARE st public.stocktakes%rowtype;BEGIN SELECT * INTO st FROM public.stocktakes WHERE id=p_stocktake_id FOR UPDATE;IF st.id IS NULL THEN RAISE EXCEPTION 'Stocktake not found';END IF;PERFORM kkmp_pos.require_manager(st.store_id);IF st.status='cancelled' THEN RETURN;END IF;IF st.status<>'counting' OR coalesce(length(trim(p_note)),0)=0 THEN RAISE EXCEPTION 'Cancel reason required';END IF;UPDATE public.stocktakes SET status='cancelled',notes=left(coalesce(notes,'')||' | Cancelled: '||p_note,1000) WHERE id=st.id;INSERT INTO public.audit_logs(store_id,actor_id,action,entity_type,entity_id) VALUES(st.store_id,auth.uid(),'stocktake_cancelled','stocktake',st.id::text);END $$;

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

REVOKE ALL ON ALL FUNCTIONS IN SCHEMA kkmp_ops FROM PUBLIC,anon,authenticated;

REVOKE ALL ON FUNCTION public.kkmp_po_create_v1(uuid,uuid,uuid,text,timestamptz) FROM PUBLIC,anon;

GRANT EXECUTE ON FUNCTION public.kkmp_po_create_v1(uuid,uuid,uuid,text,timestamptz) TO authenticated;

REVOKE ALL ON FUNCTION public.kkmp_po_add_item_v1(uuid,uuid,uuid,uuid,integer,numeric) FROM PUBLIC,anon;

GRANT EXECUTE ON FUNCTION public.kkmp_po_add_item_v1(uuid,uuid,uuid,uuid,integer,numeric) TO authenticated;

REVOKE ALL ON FUNCTION public.kkmp_po_order_v1(uuid) FROM PUBLIC,anon;

GRANT EXECUTE ON FUNCTION public.kkmp_po_order_v1(uuid) TO authenticated;

REVOKE ALL ON FUNCTION public.kkmp_po_receive_v2(uuid,uuid,jsonb) FROM PUBLIC,anon;

GRANT EXECUTE ON FUNCTION public.kkmp_po_receive_v2(uuid,uuid,jsonb) TO authenticated;

REVOKE ALL ON FUNCTION public.kkmp_stocktake_create_v2(uuid,uuid,text) FROM PUBLIC,anon;

GRANT EXECUTE ON FUNCTION public.kkmp_stocktake_create_v2(uuid,uuid,text) TO authenticated;

REVOKE ALL ON FUNCTION public.kkmp_stocktake_count_v2(uuid,integer) FROM PUBLIC,anon;

GRANT EXECUTE ON FUNCTION public.kkmp_stocktake_count_v2(uuid,integer) TO authenticated;

REVOKE ALL ON FUNCTION public.kkmp_stocktake_cancel_v2(uuid,text) FROM PUBLIC,anon;

GRANT EXECUTE ON FUNCTION public.kkmp_stocktake_cancel_v2(uuid,text) TO authenticated;

REVOKE ALL ON FUNCTION public.kkmp_stocktake_complete_v2(uuid) FROM PUBLIC,anon;

GRANT EXECUTE ON FUNCTION public.kkmp_stocktake_complete_v2(uuid) TO authenticated;

-- 011_catalog_metadata.sql

CREATE FUNCTION public.kkmp_catalog_save_v1(p_store_id uuid,p_request_id uuid,p_product_id uuid,p_name text,p_description text,p_sku text,p_price numeric,p_category_id uuid,p_status text,p_featured boolean) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$ DECLARE rid uuid; payload jsonb; BEGIN
PERFORM kkmp_pos.require_manager(p_store_id);
IF nullif(btrim(p_name),'') IS NULL OR length(p_name)>200 OR p_price IS NULL OR p_price<0 OR p_price>1000000000 OR p_price<>round(p_price,2) OR p_status IS NULL OR p_status NOT IN ('draft','active','inactive','archived') OR p_featured IS NULL OR length(coalesce(p_description,''))>2000 OR length(coalesce(p_sku,''))>100 THEN RAISE EXCEPTION 'Invalid product metadata'; END IF;
IF p_category_id IS NOT NULL AND NOT EXISTS(SELECT 1 FROM public.categories WHERE id=p_category_id AND store_id=p_store_id) THEN RAISE EXCEPTION 'Invalid category'; END IF;
payload:=jsonb_build_object('store',p_store_id,'product',p_product_id,'name',btrim(p_name),'description',p_description,'sku',p_sku,'price',p_price,'category',p_category_id,'status',p_status,'featured',p_featured);
rid:=kkmp_ops.retry(p_request_id,'catalog_save',payload); IF rid IS NOT NULL THEN RETURN rid; END IF;
IF p_product_id IS NULL THEN
INSERT INTO public.products(store_id,name,slug,description,sku,price,category_id,status,is_featured) VALUES(p_store_id,btrim(p_name),'produk-'||replace(gen_random_uuid()::text,'-',''),p_description,nullif(btrim(p_sku),''),p_price,p_category_id,p_status,p_featured) RETURNING id INTO rid;
INSERT INTO public.inventory(product_id,available_qty,reserved_qty) VALUES(rid,0,0);
ELSE
UPDATE public.products SET name=btrim(p_name),description=p_description,sku=nullif(btrim(p_sku),''),price=p_price,category_id=p_category_id,status=p_status,is_featured=p_featured,updated_at=now() WHERE id=p_product_id AND store_id=p_store_id RETURNING id INTO rid;
IF rid IS NULL THEN RAISE EXCEPTION 'Product not found'; END IF;
END IF;
PERFORM kkmp_ops.remember(p_request_id,'catalog_save',payload,rid); RETURN rid;
END $$;

REVOKE ALL ON FUNCTION public.kkmp_catalog_save_v1(uuid,uuid,uuid,text,text,text,numeric,uuid,text,boolean) FROM PUBLIC,anon,authenticated;

GRANT EXECUTE ON FUNCTION public.kkmp_catalog_save_v1(uuid,uuid,uuid,text,text,text,numeric,uuid,text,boolean) TO authenticated;

-- 012_cms_media_seo.sql

CREATE TABLE kkmp_cms.media(id uuid PRIMARY KEY DEFAULT gen_random_uuid(),mime text NOT NULL CHECK(mime IN ('image/jpeg','image/png','image/webp')),alt text NOT NULL CHECK(length(alt) BETWEEN 1 AND 200),data bytea NOT NULL CHECK(octet_length(data) BETWEEN 8 AND 262144),created_by uuid NOT NULL REFERENCES auth.users(id),created_at timestamptz NOT NULL DEFAULT now());

ALTER TABLE kkmp_cms.media ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON kkmp_cms.media FROM PUBLIC,anon,authenticated;

CREATE FUNCTION kkmp_cms.media_ref(v text) RETURNS text LANGUAGE plpgsql STABLE SET search_path=pg_catalog,public AS $$ BEGIN IF coalesce(v,'')='' THEN RETURN '';END IF;IF v !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' OR NOT EXISTS(SELECT 1 FROM kkmp_cms.media WHERE id=v::uuid) THEN RAISE EXCEPTION 'Invalid CMS image';END IF;RETURN lower(v);END $$;

CREATE OR REPLACE FUNCTION kkmp_cms.clean(p_content jsonb) RETURNS jsonb LANGUAGE plpgsql STABLE SET search_path=pg_catalog,public AS $$
DECLARE k text;result jsonb:='{}';v text;section text;item jsonb;entries jsonb;cleaned jsonb;key text;seen text[]:='{}';
BEGIN
 IF jsonb_typeof(p_content) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'Invalid content';END IF;
 FOREACH k IN ARRAY ARRAY['eyebrow','title','description','about','vision','mission','services','contact','hours'] LOOP
 IF jsonb_typeof(p_content->k) IS DISTINCT FROM 'string' THEN RAISE EXCEPTION 'Missing field %',k;END IF;v:=trim(p_content->>k);IF length(v)<1 OR length(v)>2000 THEN RAISE EXCEPTION 'Invalid field %',k;END IF;result:=result||jsonb_build_object(k,v);END LOOP;
 FOREACH k IN ARRAY ARRAY['history','seoTitle','seoDescription'] LOOP
 v:=trim(coalesce(p_content->>k,''));IF length(v)>(CASE k WHEN 'history' THEN 4000 WHEN 'seoTitle' THEN 100 ELSE 250 END) THEN RAISE EXCEPTION 'Invalid field %',k;END IF;result:=result||jsonb_build_object(k,v);END LOOP;
 result:=result||jsonb_build_object('heroImage',kkmp_cms.media_ref(p_content->>'heroImage'));
 FOREACH section IN ARRAY ARRAY['organization','gallery','news'] LOOP
 entries:=coalesce(p_content->section,'[]'::jsonb);IF jsonb_typeof(entries) IS DISTINCT FROM 'array' THEN RAISE EXCEPTION 'Invalid section';END IF;IF jsonb_array_length(entries)>30 THEN RAISE EXCEPTION 'Too many entries';END IF;cleaned:='[]';
 FOR item IN SELECT value FROM jsonb_array_elements(entries) LOOP
 IF jsonb_typeof(item) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'Invalid item';END IF;
 IF section='organization' THEN
 IF length(trim(coalesce(item->>'name',''))) NOT BETWEEN 1 AND 150 OR length(trim(coalesce(item->>'role',''))) NOT BETWEEN 1 AND 150 THEN RAISE EXCEPTION 'Name and role required';END IF;
 cleaned:=cleaned||jsonb_build_array(jsonb_build_object('name',trim(item->>'name'),'role',trim(item->>'role'),'image',kkmp_cms.media_ref(item->>'image')));
 ELSIF section='gallery' THEN
 IF length(trim(coalesce(item->>'caption',''))) NOT BETWEEN 1 AND 250 OR coalesce(item->>'image','')='' THEN RAISE EXCEPTION 'Gallery caption and image required';END IF;
 cleaned:=cleaned||jsonb_build_array(jsonb_build_object('caption',trim(item->>'caption'),'image',kkmp_cms.media_ref(item->>'image')));
 ELSE
 key:=trim(coalesce(item->>'slug',''));IF key !~ '^[a-z0-9]+(-[a-z0-9]+)*$' OR length(key)>100 OR key=ANY(seen) OR length(trim(coalesce(item->>'title',''))) NOT BETWEEN 1 AND 200 OR length(trim(coalesce(item->>'body',''))) NOT BETWEEN 1 AND 10000 THEN RAISE EXCEPTION 'Invalid news entry';END IF;
 IF coalesce(item->>'date','') !~ '^\d{4}-\d{2}-\d{2}$' THEN RAISE EXCEPTION 'News date required';END IF;PERFORM (item->>'date')::date;
 seen:=array_append(seen,key);cleaned:=cleaned||jsonb_build_array(jsonb_build_object('slug',key,'title',trim(item->>'title'),'body',trim(item->>'body'),'date',item->>'date','image',kkmp_cms.media_ref(item->>'image')));
 END IF;END LOOP;result:=result||jsonb_build_object(section,cleaned);END LOOP;RETURN result;
END $$;

CREATE FUNCTION public.kkmp_cms_media_add_v1(p_mime text,p_alt text,p_base64 text) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$ DECLARE b bytea;rid uuid;BEGIN PERFORM kkmp_cms.require_editor();IF length(coalesce(p_base64,''))>349528 OR length(trim(coalesce(p_alt,''))) NOT BETWEEN 1 AND 200 THEN RAISE EXCEPTION 'Invalid image';END IF;b:=decode(p_base64,'base64');IF NOT coalesce((p_mime='image/png' AND substring(b from 1 for 8)=decode('89504e470d0a1a0a','hex')) OR (p_mime='image/jpeg' AND substring(b from 1 for 3)=decode('ffd8ff','hex')) OR (p_mime='image/webp' AND substring(b from 1 for 4)=decode('52494646','hex') AND substring(b from 9 for 4)=decode('57454250','hex')),false) THEN RAISE EXCEPTION 'Invalid image signature';END IF;INSERT INTO kkmp_cms.media(mime,alt,data,created_by) VALUES(p_mime,trim(p_alt),b,auth.uid()) RETURNING id INTO rid;RETURN rid;END $$;

CREATE FUNCTION public.kkmp_cms_media_list_v1() RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog,public AS $$ BEGIN PERFORM kkmp_cms.require_editor();RETURN coalesce((SELECT jsonb_agg(to_jsonb(t)) FROM(SELECT id,alt,mime,created_at FROM kkmp_cms.media ORDER BY created_at DESC,id LIMIT 100)t),'[]'::jsonb);END $$;

CREATE FUNCTION public.kkmp_cms_media_read_v1(p_id uuid) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog,public AS $$ DECLARE c jsonb;allowed boolean:=false;BEGIN
 IF auth.role()='authenticated' AND auth.uid() IS NOT NULL AND coalesce(public.is_platform_super_admin(),false) THEN allowed:=true;ELSE
 SELECT r.content INTO c FROM kkmp_cms.publication p JOIN kkmp_cms.revisions r ON r.id=p.revision_id WHERE p.singleton;
 allowed:=coalesce(c->>'heroImage'=p_id::text,false) OR EXISTS(SELECT 1 FROM jsonb_array_elements(coalesce(c->'organization','[]')) v WHERE v->>'image'=p_id::text) OR EXISTS(SELECT 1 FROM jsonb_array_elements(coalesce(c->'gallery','[]')) v WHERE v->>'image'=p_id::text) OR EXISTS(SELECT 1 FROM jsonb_array_elements(coalesce(c->'news','[]')) v WHERE v->>'image'=p_id::text);
 END IF;IF NOT allowed THEN RETURN NULL;END IF;RETURN (SELECT jsonb_build_object('mime',mime,'base64',encode(data,'base64')) FROM kkmp_cms.media WHERE id=p_id);END $$;

REVOKE ALL ON FUNCTION kkmp_cms.media_ref(text) FROM PUBLIC,anon,authenticated;

REVOKE ALL ON FUNCTION public.kkmp_cms_media_add_v1(text,text,text),public.kkmp_cms_media_list_v1(),public.kkmp_cms_media_read_v1(uuid) FROM PUBLIC,anon;

GRANT EXECUTE ON FUNCTION public.kkmp_cms_media_add_v1(text,text,text),public.kkmp_cms_media_list_v1(),public.kkmp_cms_media_read_v1(uuid) TO authenticated;

GRANT EXECUTE ON FUNCTION public.kkmp_cms_media_read_v1(uuid) TO anon;

-- 013_product_primary_image.sql

CREATE FUNCTION public.kkmp_product_primary_image_v1(p_store_id uuid,p_product_id uuid,p_image_id uuid) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$ BEGIN PERFORM kkmp_pos.require_manager(p_store_id);PERFORM 1 FROM public.products WHERE id=p_product_id AND store_id=p_store_id FOR UPDATE;IF NOT FOUND OR NOT EXISTS(SELECT 1 FROM public.product_images WHERE id=p_image_id AND product_id=p_product_id) THEN RAISE EXCEPTION 'Image not found';END IF;UPDATE public.product_images SET is_primary=false WHERE product_id=p_product_id AND is_primary AND id<>p_image_id;UPDATE public.product_images SET is_primary=true WHERE product_id=p_product_id AND id=p_image_id;INSERT INTO public.audit_logs(store_id,actor_id,action,entity_type,entity_id) VALUES(p_store_id,auth.uid(),'product_primary_image','product',p_product_id::text);END $$;

REVOKE ALL ON FUNCTION public.kkmp_product_primary_image_v1(uuid,uuid,uuid) FROM PUBLIC,anon;

GRANT EXECUTE ON FUNCTION public.kkmp_product_primary_image_v1(uuid,uuid,uuid) TO authenticated;

-- 014_catalog_categories_variants.sql

CREATE FUNCTION public.kkmp_category_save_v1(p_store_id uuid,p_request_id uuid,p_category_id uuid,p_name text,p_active boolean) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
DECLARE rid uuid;payload jsonb;
BEGIN
 PERFORM kkmp_pos.require_manager(p_store_id);
 IF length(trim(coalesce(p_name,''))) NOT BETWEEN 1 AND 100 OR p_active IS NULL THEN RAISE EXCEPTION 'Invalid category';END IF;
 payload:=jsonb_build_object('store',p_store_id,'id',p_category_id,'name',trim(p_name),'active',p_active);
 rid:=kkmp_ops.retry(p_request_id,'category_save',payload);IF rid IS NOT NULL THEN RETURN rid;END IF;
 IF p_category_id IS NULL THEN INSERT INTO public.categories(store_id,name,slug,is_active) VALUES(p_store_id,trim(p_name),'kategori-'||replace(gen_random_uuid()::text,'-',''),p_active) RETURNING id INTO rid;
 ELSE UPDATE public.categories SET name=trim(p_name),is_active=p_active WHERE id=p_category_id AND store_id=p_store_id RETURNING id INTO rid;IF rid IS NULL THEN RAISE EXCEPTION 'Category not found';END IF;END IF;
 PERFORM kkmp_ops.remember(p_request_id,'category_save',payload,rid);
 INSERT INTO public.audit_logs(store_id,actor_id,action,entity_type,entity_id) VALUES(p_store_id,auth.uid(),'category_saved','category',rid::text);
 RETURN rid;
END $$;

CREATE FUNCTION public.kkmp_variant_metadata_v1(p_store_id uuid,p_request_id uuid,p_product_id uuid,p_variant_id uuid,p_name text,p_sku text,p_barcode text,p_price numeric,p_active boolean,p_weight integer,p_sort integer) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
DECLARE rid uuid;payload jsonb;current_active boolean;has_active boolean;
BEGIN
 PERFORM kkmp_pos.require_manager(p_store_id);
 IF length(trim(coalesce(p_name,''))) NOT BETWEEN 1 AND 150 OR length(coalesce(p_sku,''))>100 OR length(coalesce(p_barcode,''))>100 OR p_active IS NULL OR p_weight IS NULL OR p_weight<0 OR p_weight>1000000 OR p_sort IS NULL OR p_sort<0 OR p_sort>100000 OR (p_price IS NOT NULL AND (p_price<0 OR p_price>1000000000 OR p_price<>round(p_price,2))) THEN RAISE EXCEPTION 'Invalid variant';END IF;
 PERFORM 1 FROM public.products WHERE id=p_product_id AND store_id=p_store_id FOR UPDATE;IF NOT FOUND THEN RAISE EXCEPTION 'Product not found';END IF;
 payload:=jsonb_build_object('store',p_store_id,'product',p_product_id,'variant',p_variant_id,'name',trim(p_name),'sku',p_sku,'barcode',p_barcode,'price',p_price,'active',p_active,'weight',p_weight,'sort',p_sort);
 rid:=kkmp_ops.retry(p_request_id,'variant_metadata',payload);IF rid IS NOT NULL THEN RETURN rid;END IF;
 PERFORM 1 FROM public.inventory WHERE product_id=p_product_id ORDER BY id FOR UPDATE;
 SELECT EXISTS(SELECT 1 FROM public.product_variants WHERE product_id=p_product_id AND is_active) INTO has_active;
 IF p_active AND NOT has_active AND EXISTS(SELECT 1 FROM public.inventory WHERE product_id=p_product_id AND variant_id IS NULL AND (available_qty>0 OR reserved_qty>0)) THEN RAISE EXCEPTION 'Default stock must be reconciled before activating variants';END IF;
 IF p_variant_id IS NULL THEN
 INSERT INTO public.product_variants(product_id,name,sku,barcode,price_override,is_active,weight_grams,sort_order) VALUES(p_product_id,trim(p_name),nullif(trim(p_sku),''),nullif(trim(p_barcode),''),p_price,p_active,p_weight,p_sort) RETURNING id INTO rid;
 INSERT INTO public.inventory(product_id,variant_id,available_qty,reserved_qty) VALUES(p_product_id,rid,0,0);
 ELSE
 SELECT is_active INTO current_active FROM public.product_variants WHERE id=p_variant_id AND product_id=p_product_id FOR UPDATE;IF NOT FOUND THEN RAISE EXCEPTION 'Variant not found';END IF;
 IF current_active AND NOT p_active AND EXISTS(SELECT 1 FROM public.inventory WHERE variant_id=p_variant_id AND (available_qty>0 OR reserved_qty>0)) THEN RAISE EXCEPTION 'Variant has stock or reservations';END IF;
 UPDATE public.product_variants SET name=trim(p_name),sku=nullif(trim(p_sku),''),barcode=nullif(trim(p_barcode),''),price_override=p_price,is_active=p_active,weight_grams=p_weight,sort_order=p_sort WHERE id=p_variant_id AND product_id=p_product_id RETURNING id INTO rid;
 END IF;
 PERFORM kkmp_ops.remember(p_request_id,'variant_metadata',payload,rid);
 INSERT INTO public.audit_logs(store_id,actor_id,action,entity_type,entity_id) VALUES(p_store_id,auth.uid(),'variant_metadata_saved','product_variant',rid::text);
 RETURN rid;
END $$;

REVOKE ALL ON FUNCTION public.kkmp_category_save_v1(uuid,uuid,uuid,text,boolean),public.kkmp_variant_metadata_v1(uuid,uuid,uuid,uuid,text,text,text,numeric,boolean,integer,integer) FROM PUBLIC,anon;

GRANT EXECUTE ON FUNCTION public.kkmp_category_save_v1(uuid,uuid,uuid,text,boolean),public.kkmp_variant_metadata_v1(uuid,uuid,uuid,uuid,text,text,text,numeric,boolean,integer,integer) TO authenticated;

-- Supabase admin compatibility

ALTER TABLE public.stocktakes ADD COLUMN count_method text NOT NULL DEFAULT 'available'
 CHECK(count_method IN ('available','physical'));

CREATE OR REPLACE FUNCTION public.kkmp_stocktake_create_v2(p_store_id uuid,p_request_id uuid,p_notes text DEFAULT NULL) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$ DECLARE rid uuid;item uuid;x record;payload jsonb;BEGIN PERFORM kkmp_pos.require_staff(p_store_id);payload:=jsonb_build_object('store',p_store_id,'notes',left(p_notes,500));rid:=kkmp_ops.retry(p_request_id,'stocktake_create',payload);IF rid IS NOT NULL THEN RETURN rid;END IF;PERFORM pg_advisory_xact_lock(hashtextextended('stocktake:'||p_store_id::text,0));IF EXISTS(SELECT 1 FROM public.stocktakes WHERE store_id=p_store_id AND status='counting') THEN RAISE EXCEPTION 'A stocktake is already active';END IF;INSERT INTO public.stocktakes(store_id,status,notes,created_by,count_method) VALUES(p_store_id,'counting',left(p_notes,500),auth.uid(),'physical') RETURNING id INTO rid;FOR x IN SELECT i.id,i.product_id,i.variant_id,i.available_qty,i.reserved_qty FROM public.inventory i JOIN public.products p ON p.id=i.product_id WHERE p.store_id=p_store_id ORDER BY i.id FOR UPDATE OF i LOOP INSERT INTO public.stocktake_items(stocktake_id,product_id,variant_id,system_qty) VALUES(rid,x.product_id,x.variant_id,x.available_qty+x.reserved_qty) RETURNING id INTO item;INSERT INTO kkmp_ops.stocktake_baselines(item_id,inventory_id,available,reserved) VALUES(item,x.id,x.available_qty,x.reserved_qty);END LOOP;IF NOT FOUND THEN RAISE EXCEPTION 'No inventory for stocktake';END IF;PERFORM kkmp_ops.remember(p_request_id,'stocktake_create',payload,rid);RETURN rid;END $$;

CREATE FUNCTION kkmp_ops.guard_stocktake_row() RETURNS trigger LANGUAGE plpgsql
SET search_path=pg_catalog,public AS $$
BEGIN
 IF current_user IN ('authenticated','anon') THEN
  IF (TG_OP<>'INSERT' AND OLD.count_method='physical') OR (TG_OP<>'DELETE' AND NEW.count_method='physical') THEN
   RAISE EXCEPTION 'Physical stocktakes must be processed through their workspace';
  END IF;
 END IF;
 IF TG_OP='INSERT' AND NEW.status='counting' THEN
  PERFORM pg_advisory_xact_lock(hashtextextended('stocktake:'||NEW.store_id::text,0));
  IF EXISTS(SELECT 1 FROM public.stocktakes s WHERE s.store_id=NEW.store_id AND s.status='counting') THEN
   RAISE EXCEPTION 'A stocktake is already active';
  END IF;
 END IF;
 IF TG_OP='DELETE' THEN RETURN OLD;END IF;
 RETURN NEW;
END $$;

CREATE FUNCTION kkmp_ops.guard_stocktake_item() RETURNS trigger LANGUAGE plpgsql
SET search_path=pg_catalog,public AS $$
BEGIN
 IF current_user IN ('authenticated','anon') AND EXISTS(
  SELECT 1 FROM public.stocktakes s WHERE s.count_method='physical'
   AND ((TG_OP<>'INSERT' AND s.id=OLD.stocktake_id) OR (TG_OP<>'DELETE' AND s.id=NEW.stocktake_id))
 ) THEN RAISE EXCEPTION 'Physical stocktakes must be processed through their workspace';END IF;
 IF TG_OP='DELETE' THEN RETURN OLD;END IF;
 RETURN NEW;
END $$;

CREATE TRIGGER kkmp_stocktake_guard_row BEFORE INSERT OR UPDATE OR DELETE ON public.stocktakes
 FOR EACH ROW EXECUTE FUNCTION kkmp_ops.guard_stocktake_row();

CREATE TRIGGER kkmp_stocktake_guard_item BEFORE INSERT OR UPDATE OR DELETE ON public.stocktake_items
 FOR EACH ROW EXECUTE FUNCTION kkmp_ops.guard_stocktake_item();

REVOKE ALL ON FUNCTION kkmp_ops.guard_stocktake_row(),kkmp_ops.guard_stocktake_item() FROM PUBLIC,anon,authenticated;

CREATE OR REPLACE FUNCTION public.complete_stocktake(p_stocktake_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare s public.stocktakes%rowtype; x record; v_inv public.inventory%rowtype;
begin
 select * into s from public.stocktakes where id=p_stocktake_id for update;
 if s.id is null or not public.is_store_staff(s.store_id) then raise exception 'Not authorized'; end if;
 if s.status='completed' then return; end if;
 if s.status<>'counting' or s.count_method<>'available' then raise exception 'This stocktake must be completed in the physical stocktake workspace'; end if;
 if not exists(select 1 from public.stocktake_items where stocktake_id=s.id) then raise exception 'Stocktake has no items'; end if;
 if exists(select 1 from public.stocktake_items where stocktake_id=s.id and counted_qty is null) then raise exception 'All items must be counted'; end if;
 for x in select * from public.stocktake_items where stocktake_id=s.id order by product_id,variant_id loop
  select * into v_inv from public.inventory where product_id=x.product_id and ((x.variant_id is null and variant_id is null) or variant_id=x.variant_id) for update;
  if v_inv.id is null then raise exception 'Inventory missing'; end if;
  if x.counted_qty<0 then raise exception 'Invalid counted quantity'; end if;
  if v_inv.available_qty<>x.system_qty then raise exception 'Stock changed since the count began'; end if;
  if x.counted_qty<>v_inv.available_qty then
   update public.inventory set available_qty=x.counted_qty,updated_at=now() where id=v_inv.id;
   insert into public.inventory_movements(store_id,product_id,variant_id,movement_type,quantity,note,reference_id,actor_id) values(s.store_id,x.product_id,x.variant_id,'adjustment',x.counted_qty-v_inv.available_qty,'Stocktake adjustment',s.id,auth.uid());
  end if;
 end loop;
 update public.stocktakes set status='completed',completed_at=now() where id=s.id;
end; $function$;

CREATE FUNCTION public.kkmp_web_verify_payment_v1(p_proof_id uuid,p_approved boolean,p_note text DEFAULT NULL) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
DECLARE v public.manual_payment_proofs%rowtype;o public.orders%rowtype;pay public.payments%rowtype;oid uuid;
BEGIN
 IF auth.role() IS DISTINCT FROM 'authenticated' OR auth.uid() IS NULL OR p_approved IS NULL THEN RAISE EXCEPTION 'Authentication required' USING ERRCODE='42501';END IF;
 IF length(trim(coalesce(p_note,''))) NOT BETWEEN 1 AND 500 THEN RAISE EXCEPTION 'A review note is required';END IF;
 SELECT order_id INTO oid FROM public.manual_payment_proofs WHERE id=p_proof_id FOR UPDATE;
 SELECT * INTO o FROM public.orders WHERE id=oid FOR UPDATE;
 IF o.id IS NULL OR NOT coalesce(public.is_store_staff(o.store_id),false) THEN RAISE EXCEPTION 'Not authorized' USING ERRCODE='42501';END IF;
 SELECT * INTO v FROM public.manual_payment_proofs WHERE id=p_proof_id AND order_id=o.id FOR UPDATE;
 IF v.id IS NULL OR v.user_id IS DISTINCT FROM o.user_id OR v.status<>'pending' THEN RAISE EXCEPTION 'Proof not eligible for review';END IF;
 IF p_approved THEN
  SELECT * INTO pay FROM public.payments WHERE id=v.payment_id AND order_id=o.id FOR UPDATE;
  IF o.payment_method<>'manual_transfer' OR o.status<>'pending_payment' OR o.payment_status<>'pending' OR pay.id IS NULL OR pay.status<>'pending' OR pay.method<>'manual_transfer' OR v.amount IS DISTINCT FROM o.total_amount OR pay.amount IS DISTINCT FROM o.total_amount OR (o.payment_due_at IS NOT NULL AND v.created_at>o.payment_due_at) OR (v.proof_path IS NULL OR split_part(v.proof_path,'/',1)<>o.user_id::text
    OR split_part(v.proof_path,'/',2)<>o.id::text
    OR split_part(v.proof_path,'/',3) !~* '^[a-z0-9_-]+\.(jpg|jpeg|png|webp|pdf)$'
    OR split_part(v.proof_path,'/',4)<>''
    OR NOT EXISTS(SELECT 1 FROM storage.objects WHERE bucket_id='payment-proofs' AND name=v.proof_path)) THEN RAISE EXCEPTION 'Payment amount, proof or order state requires reconciliation';END IF;
 END IF;
 UPDATE public.manual_payment_proofs SET status=CASE WHEN p_approved THEN 'approved' ELSE 'rejected' END,admin_note=left(p_note,500),verified_by=auth.uid(),verified_at=now(),updated_at=now() WHERE id=v.id;
 IF p_approved THEN
  UPDATE public.orders SET status='paid',payment_status='paid',updated_at=now() WHERE id=o.id;
  UPDATE public.payments SET status='paid',paid_at=now(),updated_at=now() WHERE id=pay.id;
  INSERT INTO public.order_status_history(order_id,status,note,actor_id) VALUES(o.id,'paid',coalesce(left(p_note,500),'Manual transfer verified'),auth.uid());
  INSERT INTO public.notifications(user_id,type,title,body,data) VALUES(o.user_id,'payment','Pembayaran terverifikasi','Pembayaran pesanan '||o.order_number||' sudah diterima.',jsonb_build_object('order_id',o.id));
 ELSE
  INSERT INTO public.notifications(user_id,type,title,body,data) VALUES(o.user_id,'payment','Bukti pembayaran ditolak',coalesce(left(p_note,500),'Silakan unggah ulang bukti pembayaran yang valid.'),jsonb_build_object('order_id',o.id));
 END IF;
 INSERT INTO public.audit_logs(store_id,actor_id,action,entity_type,entity_id,new_value) VALUES(o.store_id,auth.uid(),'payment_proof_reviewed','payment_proof',v.id::text,jsonb_build_object('approved',p_approved));
END $$;

CREATE FUNCTION public.kkmp_web_order_status_v1(p_order_id uuid,p_status text,p_note text DEFAULT NULL)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
DECLARE o public.orders%rowtype;
BEGIN
 SELECT * INTO o FROM public.orders WHERE id=p_order_id FOR UPDATE;
 IF o.id IS NULL THEN RAISE EXCEPTION 'Order not found' USING ERRCODE='42501';END IF;
 PERFORM kkmp_pos.require_staff(o.store_id);
 IF p_status IS NULL THEN RAISE EXCEPTION 'Order status is required';END IF;
 IF p_status='paid' AND o.payment_method='manual_transfer' THEN RAISE EXCEPTION 'Verify the payment proof first';END IF;
 IF p_status='refunded' AND NOT EXISTS(SELECT 1 FROM public.refunds WHERE order_id=o.id AND status='completed') THEN
  RAISE EXCEPTION 'A completed refund record is required';
 END IF;
 PERFORM public.admin_update_order_status(o.id,p_status,left(p_note,500));
END $$;

CREATE FUNCTION public.kkmp_web_return_status_v1(p_return_id uuid,p_status text,p_note text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
DECLARE r public.returns%rowtype;o public.orders%rowtype;
BEGIN
 PERFORM kkmp_cms.require_editor();
 IF p_status IS NULL OR length(trim(coalesce(p_note,''))) NOT BETWEEN 1 AND 500 THEN RAISE EXCEPTION 'Return status and note are required';END IF;
 SELECT * INTO r FROM public.returns WHERE id=p_return_id FOR UPDATE;
 IF r.id IS NULL THEN RAISE EXCEPTION 'Return not found';END IF;
 SELECT * INTO o FROM public.orders WHERE id=r.order_id FOR UPDATE;
 IF p_status IN ('approved','item_returning','item_received','refunded') AND EXISTS(
  SELECT 1 FROM public.returns other WHERE other.order_id=o.id AND other.id<>r.id
   AND other.status IN ('approved','item_returning','item_received','refunded','closed')
 ) THEN RAISE EXCEPTION 'Another return is already being processed for this order';END IF;
 IF p_status='refunded' AND (r.status<>'item_received' OR o.payment_status<>'paid' OR EXISTS(
  SELECT 1 FROM public.refunds f WHERE f.order_id=o.id AND f.status='completed'
 )) THEN RAISE EXCEPTION 'Confirm receipt and reconcile the order payment before recording the refund';END IF;
 PERFORM public.superadmin_update_return_status(r.id,p_status,trim(p_note));
END $$;

REVOKE ALL ON FUNCTION public.kkmp_web_verify_payment_v1(uuid,boolean,text),
 public.kkmp_web_order_status_v1(uuid,text,text),public.kkmp_web_return_status_v1(uuid,text,text) FROM PUBLIC,anon;

GRANT EXECUTE ON FUNCTION public.kkmp_web_verify_payment_v1(uuid,boolean,text),
 public.kkmp_web_order_status_v1(uuid,text,text),public.kkmp_web_return_status_v1(uuid,text,text) TO authenticated;

CREATE OR REPLACE FUNCTION public.kkmp_stocktake_count_v2(p_item_id uuid,p_counted_qty integer) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$ DECLARE st public.stocktakes%rowtype;sid uuid;BEGIN SELECT stocktake_id INTO sid FROM public.stocktake_items WHERE id=p_item_id;SELECT * INTO st FROM public.stocktakes WHERE id=sid FOR UPDATE;IF st.id IS NULL THEN RAISE EXCEPTION 'Stocktake not found';END IF;PERFORM kkmp_pos.require_staff(st.store_id);IF st.status<>'counting' OR (st.count_method='physical' AND NOT EXISTS(SELECT 1 FROM kkmp_ops.stocktake_baselines WHERE item_id=p_item_id)) OR p_counted_qty IS NULL OR p_counted_qty<0 OR p_counted_qty>100000000 THEN RAISE EXCEPTION 'Invalid physical count';END IF;UPDATE public.stocktake_items SET counted_qty=p_counted_qty WHERE id=p_item_id;END $$;

CREATE OR REPLACE FUNCTION public.kkmp_stocktake_complete_v2(p_stocktake_id uuid) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
DECLARE st public.stocktakes%rowtype;x record;i public.inventory%rowtype;delta integer;cost numeric;mv uuid;
BEGIN SELECT * INTO st FROM public.stocktakes WHERE id=p_stocktake_id FOR UPDATE;IF st.id IS NULL THEN RAISE EXCEPTION 'Stocktake not found';END IF;PERFORM kkmp_pos.require_manager(st.store_id);IF st.status='completed' THEN RETURN;END IF;IF st.status<>'counting' THEN RAISE EXCEPTION 'Stocktake not counting';END IF;
 IF st.count_method='available' THEN PERFORM public.complete_stocktake(st.id);RETURN;END IF;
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

COMMIT;
