-- Protect internal cost and CMS draft. QA migration; aborts before touching historical HPP.
-- statement
DO $$ BEGIN IF EXISTS(SELECT 1 FROM public.products WHERE cost_price IS NOT NULL) THEN RAISE EXCEPTION 'Existing legacy HPP must be migrated by approved reconciliation before this release';END IF;IF EXISTS(SELECT 1 FROM public.app_settings WHERE key='kkmp_web_landing_v1' AND is_public) THEN RAISE EXCEPTION 'Existing draft is public; review publication before migration';END IF;END $$;

-- statement
CREATE TABLE kkmp_pos.product_costs(product_id uuid PRIMARY KEY REFERENCES public.products(id),unit_cost numeric(18,2) NOT NULL CHECK(unit_cost>=0),updated_by uuid NOT NULL REFERENCES auth.users(id),updated_at timestamptz NOT NULL DEFAULT now());

-- statement
CREATE TABLE kkmp_pos.cost_audit(id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,product_id uuid NOT NULL,store_id uuid NOT NULL,actor_id uuid NOT NULL,old_cost numeric(18,2),new_cost numeric(18,2) NOT NULL,created_at timestamptz NOT NULL DEFAULT now());

-- statement
ALTER TABLE kkmp_pos.product_costs ENABLE ROW LEVEL SECURITY;

-- statement
ALTER TABLE kkmp_pos.cost_audit ENABLE ROW LEVEL SECURITY;

-- statement
REVOKE ALL ON kkmp_pos.product_costs,kkmp_pos.cost_audit FROM PUBLIC,anon,authenticated,kkmp_authenticated_permissions;

-- statement
ALTER TABLE public.products ADD CONSTRAINT kkmp_no_legacy_public_cost CHECK(cost_price IS NULL);

-- statement
ALTER POLICY kkmp_web_landing_authenticated_read ON public.app_settings TO kkmp_authenticated_permissions USING(key='kkmp_web_landing_v1' AND public.is_platform_super_admin());

-- statement
CREATE OR REPLACE FUNCTION public.kkmp_pos_catalog_v1(p_store_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'public'
AS $function$ DECLARE result jsonb; BEGIN PERFORM kkmp_pos.require_staff(p_store_id); SELECT coalesce(jsonb_agg(to_jsonb(t)),'[]'::jsonb) INTO result FROM (SELECT i.id AS inventory_id,p.id AS product_id,p.name AS product_name,v.name AS variant_name,coalesce(v.sku,p.sku) AS sku,coalesce(v.barcode,p.barcode) AS barcode,coalesce(v.price_override,p.price) AS price,i.available_qty,pc.unit_cost IS NOT NULL AS has_cost,CASE WHEN kkmp_pos.manager(p_store_id) THEN pc.unit_cost END AS cost_price FROM public.inventory i JOIN public.products p ON p.id=i.product_id LEFT JOIN kkmp_pos.product_costs pc ON pc.product_id=p.id LEFT JOIN public.product_variants v ON v.id=i.variant_id AND v.product_id=p.id WHERE p.store_id=p_store_id AND p.status='active' AND (i.variant_id IS NULL OR v.is_active) AND (i.variant_id IS NOT NULL OR NOT EXISTS(SELECT 1 FROM public.product_variants vv WHERE vv.product_id=p.id AND vv.is_active)) ORDER BY p.name,i.id LIMIT 500) t; RETURN result; END $function$;

-- statement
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

-- statement
CREATE OR REPLACE FUNCTION public.kkmp_pos_set_cost_v1(p_store_id uuid,p_product_id uuid,p_cost numeric) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$ DECLARE old_cost numeric;BEGIN PERFORM kkmp_pos.require_manager(p_store_id);IF p_cost IS NULL OR p_cost<0 OR p_cost>1000000000 OR round(p_cost,2)<>p_cost THEN RAISE EXCEPTION 'Invalid cost';END IF;PERFORM 1 FROM public.products WHERE id=p_product_id AND store_id=p_store_id FOR UPDATE;IF NOT FOUND THEN RAISE EXCEPTION 'Product not found';END IF;SELECT unit_cost INTO old_cost FROM kkmp_pos.product_costs WHERE product_id=p_product_id;INSERT INTO kkmp_pos.product_costs(product_id,unit_cost,updated_by) VALUES(p_product_id,p_cost,auth.uid()) ON CONFLICT(product_id) DO UPDATE SET unit_cost=excluded.unit_cost,updated_by=excluded.updated_by,updated_at=now();INSERT INTO kkmp_pos.cost_audit(product_id,store_id,actor_id,old_cost,new_cost) VALUES(p_product_id,p_store_id,auth.uid(),old_cost,p_cost);INSERT INTO public.audit_logs(store_id,actor_id,action,entity_type,entity_id) VALUES(p_store_id,auth.uid(),'pos_cost_set','product',p_product_id::text);END $$;

-- statement
CREATE FUNCTION public.kkmp_warehouse_products_v1(p_store_id uuid) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog,public AS $$ DECLARE result jsonb;BEGIN PERFORM kkmp_pos.require_staff(p_store_id);SELECT coalesce(jsonb_agg(to_jsonb(t)),'[]'::jsonb) INTO result FROM(SELECT p.id,p.name,p.sku,pc.unit_cost AS cost_price,coalesce((SELECT jsonb_agg(jsonb_build_object('id',v.id,'name',v.name,'sku',v.sku) ORDER BY v.sort_order,v.id) FROM public.product_variants v WHERE v.product_id=p.id AND v.is_active),'[]'::jsonb) AS product_variants FROM public.products p LEFT JOIN kkmp_pos.product_costs pc ON pc.product_id=p.id WHERE p.store_id=p_store_id AND p.status<>'archived' ORDER BY p.name,p.id LIMIT 1000)t;RETURN result;END $$;

-- statement
REVOKE ALL ON FUNCTION public.kkmp_warehouse_products_v1(uuid) FROM PUBLIC,anon;

-- statement
GRANT EXECUTE ON FUNCTION public.kkmp_warehouse_products_v1(uuid) TO authenticated,kkmp_authenticated_permissions;
