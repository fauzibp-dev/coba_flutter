-- QA migration only; do not apply to live until review.
-- statement
CREATE SCHEMA kkmp_cms;

-- statement
REVOKE ALL ON SCHEMA kkmp_cms FROM PUBLIC,anon,authenticated,kkmp_authenticated_permissions;

-- statement
CREATE TABLE kkmp_cms.revisions(id uuid PRIMARY KEY DEFAULT gen_random_uuid(),content jsonb NOT NULL,author_id uuid NOT NULL REFERENCES auth.users(id),created_at timestamptz NOT NULL DEFAULT now());

-- statement
CREATE TABLE kkmp_cms.publication(singleton boolean PRIMARY KEY DEFAULT true CHECK(singleton),revision_id uuid NOT NULL REFERENCES kkmp_cms.revisions(id),published_at timestamptz NOT NULL DEFAULT now(),published_by uuid NOT NULL REFERENCES auth.users(id));

-- statement
ALTER TABLE kkmp_cms.revisions ENABLE ROW LEVEL SECURITY;

-- statement
ALTER TABLE kkmp_cms.publication ENABLE ROW LEVEL SECURITY;

-- statement
REVOKE ALL ON ALL TABLES IN SCHEMA kkmp_cms FROM PUBLIC,anon,authenticated,kkmp_authenticated_permissions;

-- statement
CREATE FUNCTION kkmp_cms.clean(p_content jsonb) RETURNS jsonb LANGUAGE plpgsql IMMUTABLE SET search_path=pg_catalog,public AS $$ DECLARE k text;result jsonb:='{}';v text;BEGIN IF jsonb_typeof(p_content) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'Invalid content';END IF;FOREACH k IN ARRAY ARRAY['eyebrow','title','description','about','vision','mission','services','contact','hours'] LOOP IF jsonb_typeof(p_content->k) IS DISTINCT FROM 'string' THEN RAISE EXCEPTION 'Missing field %',k; END IF;v:=trim(p_content->>k);IF length(v)<1 OR length(v)>2000 THEN RAISE EXCEPTION 'Invalid field %',k;END IF;result:=result||jsonb_build_object(k,v);END LOOP;RETURN result;END $$;

-- statement
CREATE FUNCTION kkmp_cms.require_editor() RETURNS void LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog,public AS $$ BEGIN IF auth.role() IS DISTINCT FROM 'authenticated' OR auth.uid() IS NULL OR NOT coalesce(public.is_platform_super_admin(),false) THEN RAISE EXCEPTION 'CMS access denied' USING ERRCODE='42501';END IF;END $$;

-- statement
CREATE FUNCTION public.kkmp_cms_save_v1(p_content jsonb) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$ DECLARE v jsonb;rid uuid;BEGIN PERFORM kkmp_cms.require_editor();v:=kkmp_cms.clean(p_content);INSERT INTO kkmp_cms.revisions(content,author_id) VALUES(v,auth.uid()) RETURNING id INTO rid;INSERT INTO public.app_settings(key,value,is_public,updated_by,updated_at) VALUES('kkmp_web_landing_v1',v,false,auth.uid(),now()) ON CONFLICT(key) DO UPDATE SET value=excluded.value,is_public=false,updated_by=excluded.updated_by,updated_at=excluded.updated_at;INSERT INTO public.audit_logs(actor_id,action,entity_type,entity_id) VALUES(auth.uid(),'cms_draft_saved','cms_revision',rid::text);RETURN rid;END $$;

-- statement
CREATE FUNCTION public.kkmp_cms_admin_v1() RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog,public AS $$ BEGIN PERFORM kkmp_cms.require_editor();RETURN jsonb_build_object('published',(SELECT to_jsonb(p) FROM kkmp_cms.publication p),'revisions',coalesce((SELECT jsonb_agg(to_jsonb(t)) FROM(SELECT id,created_at,content->>'title' AS title FROM kkmp_cms.revisions ORDER BY created_at DESC,id LIMIT 20)t),'[]'::jsonb));END $$;

-- statement
CREATE FUNCTION public.kkmp_cms_publish_v1(p_revision_id uuid) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$ BEGIN PERFORM kkmp_cms.require_editor();IF NOT EXISTS(SELECT 1 FROM kkmp_cms.revisions WHERE id=p_revision_id) THEN RAISE EXCEPTION 'Revision not found';END IF;INSERT INTO kkmp_cms.publication(singleton,revision_id,published_by) VALUES(true,p_revision_id,auth.uid()) ON CONFLICT(singleton) DO UPDATE SET revision_id=excluded.revision_id,published_at=now(),published_by=excluded.published_by;INSERT INTO public.audit_logs(actor_id,action,entity_type,entity_id) VALUES(auth.uid(),'cms_published','cms_revision',p_revision_id::text);END $$;

-- statement
CREATE FUNCTION public.kkmp_cms_unpublish_v1() RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$ DECLARE rid uuid;BEGIN PERFORM kkmp_cms.require_editor();DELETE FROM kkmp_cms.publication WHERE singleton RETURNING revision_id INTO rid;IF rid IS NOT NULL THEN INSERT INTO public.audit_logs(actor_id,action,entity_type,entity_id) VALUES(auth.uid(),'cms_unpublished','cms_revision',rid::text);END IF;END $$;

-- statement
CREATE FUNCTION public.kkmp_cms_public_v1() RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog,public AS $$ SELECT kkmp_cms.clean(r.content) FROM kkmp_cms.publication p JOIN kkmp_cms.revisions r ON r.id=p.revision_id WHERE p.singleton $$;

-- statement
CREATE FUNCTION public.kkmp_web_catalog_v1(p_query text DEFAULT '',p_category uuid DEFAULT NULL,p_page integer DEFAULT 1,p_product uuid DEFAULT NULL) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog,public AS $$ DECLARE result jsonb;BEGIN IF p_page IS NULL OR p_page<1 OR p_page>1000 OR length(coalesce(p_query,''))>100 THEN RAISE EXCEPTION 'Invalid catalog query';END IF;SELECT coalesce(jsonb_agg(to_jsonb(t)),'[]'::jsonb) INTO result FROM (SELECT p.id,p.name,p.price,p.unit,p.short_description,p.description,p.category_id,coalesce((SELECT jsonb_agg(jsonb_build_object('image_url',i.image_url,'is_primary',i.is_primary) ORDER BY i.sort_order,i.id) FROM public.product_images i WHERE i.product_id=p.id),'[]'::jsonb) AS product_images,coalesce((SELECT jsonb_agg(jsonb_build_object('id',v.id,'name',v.name,'price_override',v.price_override,'is_active',v.is_active)) FROM public.product_variants v WHERE v.product_id=p.id AND v.is_active),'[]'::jsonb) AS product_variants,coalesce((SELECT jsonb_agg(jsonb_build_object('available_qty',i.available_qty,'variant_id',i.variant_id)) FROM public.inventory i WHERE i.product_id=p.id AND (i.variant_id IS NULL OR EXISTS(SELECT 1 FROM public.product_variants v WHERE v.id=i.variant_id AND v.product_id=p.id AND v.is_active))),'[]'::jsonb) AS inventory FROM public.products p JOIN public.stores s ON s.id=p.store_id WHERE p.status='active' AND s.is_active AND (p_product IS NULL OR p.id=p_product) AND (p_category IS NULL OR p.category_id=p_category) AND (coalesce(p_query,'')='' OR strpos(lower(p.name),lower(p_query))>0) ORDER BY p.created_at DESC,p.id LIMIT 25 OFFSET ((p_page-1)*24))t;RETURN result;END $$;

-- statement
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA kkmp_cms FROM PUBLIC,anon,authenticated,kkmp_authenticated_permissions;

-- statement
REVOKE ALL ON FUNCTION public.kkmp_cms_save_v1(jsonb) FROM PUBLIC,anon;

-- statement
GRANT EXECUTE ON FUNCTION public.kkmp_cms_save_v1(jsonb) TO authenticated,kkmp_authenticated_permissions;

-- statement
REVOKE ALL ON FUNCTION public.kkmp_cms_admin_v1() FROM PUBLIC,anon;

-- statement
GRANT EXECUTE ON FUNCTION public.kkmp_cms_admin_v1() TO authenticated,kkmp_authenticated_permissions;

-- statement
REVOKE ALL ON FUNCTION public.kkmp_cms_publish_v1(uuid) FROM PUBLIC,anon;

-- statement
GRANT EXECUTE ON FUNCTION public.kkmp_cms_publish_v1(uuid) TO authenticated,kkmp_authenticated_permissions;

-- statement
REVOKE ALL ON FUNCTION public.kkmp_cms_unpublish_v1() FROM PUBLIC,anon;

-- statement
GRANT EXECUTE ON FUNCTION public.kkmp_cms_unpublish_v1() TO authenticated,kkmp_authenticated_permissions;

-- statement
REVOKE ALL ON FUNCTION public.kkmp_cms_public_v1() FROM PUBLIC;

-- statement
GRANT EXECUTE ON FUNCTION public.kkmp_cms_public_v1() TO anon,authenticated,kkmp_authenticated_permissions;

-- statement
REVOKE ALL ON FUNCTION public.kkmp_web_catalog_v1(text,uuid,integer,uuid) FROM PUBLIC;

-- statement
GRANT EXECUTE ON FUNCTION public.kkmp_web_catalog_v1(text,uuid,integer,uuid) TO anon,authenticated,kkmp_authenticated_permissions;
