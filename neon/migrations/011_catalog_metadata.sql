-- QA only. Metadata changes never overwrite inventory. Legacy Android stock mutation needs coordinated migration before production.
-- statement
CREATE FUNCTION public.kkmp_catalog_save_v1(p_store_id uuid,p_request_id uuid,p_product_id uuid,p_name text,p_description text,p_sku text,p_price numeric,p_category_id uuid,p_status text,p_featured boolean) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$ DECLARE rid uuid; payload jsonb; BEGIN
PERFORM kkmp_pos.require_manager(p_store_id);
IF nullif(btrim(p_name),'') IS NULL OR length(p_name)>200 OR p_price IS NULL OR p_price<0 OR p_price>1000000000 OR p_price<>round(p_price,2) OR p_status IS NULL OR p_status NOT IN ('draft','active','archived') OR p_featured IS NULL OR length(coalesce(p_description,''))>2000 OR length(coalesce(p_sku,''))>100 THEN RAISE EXCEPTION 'Invalid product metadata'; END IF;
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

-- statement
REVOKE ALL ON FUNCTION public.kkmp_catalog_save_v1(uuid,uuid,uuid,text,text,text,numeric,uuid,text,boolean) FROM PUBLIC,anon,authenticated,kkmp_authenticated_permissions;

-- statement
GRANT EXECUTE ON FUNCTION public.kkmp_catalog_save_v1(uuid,uuid,uuid,text,text,text,numeric,uuid,text,boolean) TO kkmp_authenticated_permissions;
