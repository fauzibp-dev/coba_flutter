-- statement
CREATE FUNCTION public.kkmp_product_primary_image_v1(p_store_id uuid,p_product_id uuid,p_image_id uuid) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$ BEGIN PERFORM kkmp_pos.require_manager(p_store_id);PERFORM 1 FROM public.products WHERE id=p_product_id AND store_id=p_store_id FOR UPDATE;IF NOT FOUND OR NOT EXISTS(SELECT 1 FROM public.product_images WHERE id=p_image_id AND product_id=p_product_id) THEN RAISE EXCEPTION 'Image not found';END IF;UPDATE public.product_images SET is_primary=false WHERE product_id=p_product_id AND is_primary AND id<>p_image_id;UPDATE public.product_images SET is_primary=true WHERE product_id=p_product_id AND id=p_image_id;INSERT INTO public.audit_logs(store_id,actor_id,action,entity_type,entity_id) VALUES(p_store_id,auth.uid(),'product_primary_image','product',p_product_id::text);END $$;

-- statement
REVOKE ALL ON FUNCTION public.kkmp_product_primary_image_v1(uuid,uuid,uuid) FROM PUBLIC,anon;

-- statement
GRANT EXECUTE ON FUNCTION public.kkmp_product_primary_image_v1(uuid,uuid,uuid) TO authenticated,kkmp_authenticated_permissions;
