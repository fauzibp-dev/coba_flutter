-- QA only; preserves all existing inventory and reservations.
-- statement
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

-- statement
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

-- statement
REVOKE ALL ON FUNCTION public.kkmp_category_save_v1(uuid,uuid,uuid,text,boolean),public.kkmp_variant_metadata_v1(uuid,uuid,uuid,uuid,text,text,text,numeric,boolean,integer,integer) FROM PUBLIC,anon;

-- statement
GRANT EXECUTE ON FUNCTION public.kkmp_category_save_v1(uuid,uuid,uuid,text,boolean),public.kkmp_variant_metadata_v1(uuid,uuid,uuid,uuid,text,text,text,numeric,boolean,integer,integer) TO authenticated,kkmp_authenticated_permissions;
