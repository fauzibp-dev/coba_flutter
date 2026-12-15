-- statement
CREATE TABLE kkmp_cms.media(id uuid PRIMARY KEY DEFAULT gen_random_uuid(),mime text NOT NULL CHECK(mime IN ('image/jpeg','image/png','image/webp')),alt text NOT NULL CHECK(length(alt) BETWEEN 1 AND 200),data bytea NOT NULL CHECK(octet_length(data) BETWEEN 8 AND 262144),created_by uuid NOT NULL REFERENCES auth.users(id),created_at timestamptz NOT NULL DEFAULT now());

-- statement
ALTER TABLE kkmp_cms.media ENABLE ROW LEVEL SECURITY;

-- statement
REVOKE ALL ON kkmp_cms.media FROM PUBLIC,anon,authenticated,kkmp_authenticated_permissions;

-- statement
CREATE FUNCTION kkmp_cms.media_ref(v text) RETURNS text LANGUAGE plpgsql STABLE SET search_path=pg_catalog,public AS $$ BEGIN IF coalesce(v,'')='' THEN RETURN '';END IF;IF v !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' OR NOT EXISTS(SELECT 1 FROM kkmp_cms.media WHERE id=v::uuid) THEN RAISE EXCEPTION 'Invalid CMS image';END IF;RETURN lower(v);END $$;

-- statement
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

-- statement
CREATE FUNCTION public.kkmp_cms_media_add_v1(p_mime text,p_alt text,p_base64 text) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$ DECLARE b bytea;rid uuid;BEGIN PERFORM kkmp_cms.require_editor();IF length(coalesce(p_base64,''))>349528 OR length(trim(coalesce(p_alt,''))) NOT BETWEEN 1 AND 200 THEN RAISE EXCEPTION 'Invalid image';END IF;b:=decode(p_base64,'base64');IF NOT coalesce((p_mime='image/png' AND substring(b from 1 for 8)=decode('89504e470d0a1a0a','hex')) OR (p_mime='image/jpeg' AND substring(b from 1 for 3)=decode('ffd8ff','hex')) OR (p_mime='image/webp' AND substring(b from 1 for 4)=decode('52494646','hex') AND substring(b from 9 for 4)=decode('57454250','hex')),false) THEN RAISE EXCEPTION 'Invalid image signature';END IF;INSERT INTO kkmp_cms.media(mime,alt,data,created_by) VALUES(p_mime,trim(p_alt),b,auth.uid()) RETURNING id INTO rid;RETURN rid;END $$;

-- statement
CREATE FUNCTION public.kkmp_cms_media_list_v1() RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog,public AS $$ BEGIN PERFORM kkmp_cms.require_editor();RETURN coalesce((SELECT jsonb_agg(to_jsonb(t)) FROM(SELECT id,alt,mime,created_at FROM kkmp_cms.media ORDER BY created_at DESC,id LIMIT 100)t),'[]'::jsonb);END $$;

-- statement
CREATE FUNCTION public.kkmp_cms_media_read_v1(p_id uuid) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog,public AS $$ DECLARE c jsonb;allowed boolean:=false;BEGIN
 IF auth.role()='authenticated' AND auth.uid() IS NOT NULL AND coalesce(public.is_platform_super_admin(),false) THEN allowed:=true;ELSE
 SELECT r.content INTO c FROM kkmp_cms.publication p JOIN kkmp_cms.revisions r ON r.id=p.revision_id WHERE p.singleton;
 allowed:=coalesce(c->>'heroImage'=p_id::text,false) OR EXISTS(SELECT 1 FROM jsonb_array_elements(coalesce(c->'organization','[]')) v WHERE v->>'image'=p_id::text) OR EXISTS(SELECT 1 FROM jsonb_array_elements(coalesce(c->'gallery','[]')) v WHERE v->>'image'=p_id::text) OR EXISTS(SELECT 1 FROM jsonb_array_elements(coalesce(c->'news','[]')) v WHERE v->>'image'=p_id::text);
 END IF;IF NOT allowed THEN RETURN NULL;END IF;RETURN (SELECT jsonb_build_object('mime',mime,'base64',encode(data,'base64')) FROM kkmp_cms.media WHERE id=p_id);END $$;

-- statement
REVOKE ALL ON FUNCTION kkmp_cms.media_ref(text) FROM PUBLIC,anon,authenticated,kkmp_authenticated_permissions;

-- statement
REVOKE ALL ON FUNCTION public.kkmp_cms_media_add_v1(text,text,text),public.kkmp_cms_media_list_v1(),public.kkmp_cms_media_read_v1(uuid) FROM PUBLIC,anon;

-- statement
GRANT EXECUTE ON FUNCTION public.kkmp_cms_media_add_v1(text,text,text),public.kkmp_cms_media_list_v1(),public.kkmp_cms_media_read_v1(uuid) TO authenticated,kkmp_authenticated_permissions;

-- statement
GRANT EXECUTE ON FUNCTION public.kkmp_cms_media_read_v1(uuid) TO anon;
