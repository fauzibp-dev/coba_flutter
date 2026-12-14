CREATE OR REPLACE FUNCTION public.kkmp_sync_identity_v1()
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $function$
DECLARE
  account_id uuid := auth.uid();
  claims jsonb := auth.jwt();
  account_email text := NULLIF(claims->>'email', '');
  display_name text := NULLIF(left(claims->>'name', 120), '');
BEGIN
  IF account_id IS NULL OR claims->>'role' IS DISTINCT FROM 'authenticated' THEN
    RAISE EXCEPTION 'Authentication required' USING ERRCODE = '42501';
  END IF;

  INSERT INTO auth.users AS legacy_user
    (id, aud, role, email, raw_user_meta_data, created_at, updated_at, is_sso_user, is_anonymous)
  VALUES
    (account_id, 'authenticated', 'authenticated', account_email,
     jsonb_build_object('full_name', display_name), now(), now(), false, false)
  ON CONFLICT (id) DO UPDATE
  SET email = COALESCE(EXCLUDED.email, legacy_user.email), updated_at = now()
  WHERE EXCLUDED.email IS NOT NULL AND legacy_user.email IS DISTINCT FROM EXCLUDED.email;
END;
$function$;

-- statement
REVOKE ALL ON FUNCTION public.kkmp_sync_identity_v1() FROM PUBLIC, anon;

-- statement
GRANT EXECUTE ON FUNCTION public.kkmp_sync_identity_v1() TO authenticated;

-- statement
CREATE OR REPLACE FUNCTION public.kkmp_media_allowed_v1(
  p_bucket text,
  p_object_key text,
  p_operation text
)
RETURNS boolean
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $function$
DECLARE
  account_id uuid := auth.uid();
  segments text[] := string_to_array(p_object_key, '/');
  directory_id uuid;
  resource_id uuid;
  uuid_pattern constant text := '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$';
BEGIN
  IF account_id IS NULL OR auth.role() IS DISTINCT FROM 'authenticated'
    OR p_operation IS NULL OR p_operation NOT IN ('read', 'upload', 'delete')
    OR array_length(segments, 1) IS DISTINCT FROM 3
    OR lower(segments[1]) !~ uuid_pattern OR lower(segments[2]) !~ uuid_pattern
    OR segments[3] !~ '^[A-Za-z0-9_-]+[.][A-Za-z0-9]+$'
  THEN
    RETURN false;
  END IF;

  directory_id := segments[1]::uuid;
  resource_id := segments[2]::uuid;

  IF p_bucket = 'product-images' THEN
    RETURN is_store_staff(directory_id) AND EXISTS (
      SELECT FROM public.products
      WHERE id = resource_id AND store_id = directory_id
    );
  END IF;

  IF p_operation = 'delete' THEN
    RETURN false;
  END IF;

  IF p_bucket = 'payment-proofs' THEN
    RETURN EXISTS (
      SELECT FROM public.orders o
      WHERE o.id = resource_id AND o.user_id = directory_id
        AND (o.user_id = account_id OR (p_operation = 'read' AND is_store_staff(o.store_id)))
    );
  ELSIF p_bucket = 'chat-attachments' THEN
    RETURN EXISTS (
      SELECT FROM public.conversations c
      WHERE c.id = resource_id
        AND (p_operation = 'read' OR directory_id = account_id)
        AND (c.customer_id = account_id OR is_store_staff(c.store_id))
    );
  ELSIF p_bucket = 'return-evidence' THEN
    RETURN EXISTS (
      SELECT FROM public.returns r JOIN public.orders o ON o.id = r.order_id
      WHERE r.id = resource_id AND r.user_id = directory_id
        AND (r.user_id = account_id OR (p_operation = 'read' AND is_store_staff(o.store_id)))
    );
  ELSIF p_bucket = 'review-images' THEN
    RETURN account_id = directory_id AND EXISTS (
      SELECT FROM public.reviews
      WHERE id = resource_id AND user_id = account_id
    );
  END IF;

  RETURN false;
END;
$function$;

-- statement
REVOKE ALL ON FUNCTION public.kkmp_media_allowed_v1(text, text, text) FROM PUBLIC, anon;

-- statement
GRANT EXECUTE ON FUNCTION public.kkmp_media_allowed_v1(text, text, text) TO authenticated;

-- statement
REVOKE EXECUTE ON FUNCTION public.expire_unpaid_orders() FROM PUBLIC, anon;

-- statement
CREATE OR REPLACE FUNCTION public.kkmp_review_image_visible_v1(p_object_key text)
RETURNS boolean
LANGUAGE sql
STABLE
SET search_path = pg_catalog, public
AS $function$
  SELECT EXISTS (
    SELECT FROM public.review_images i JOIN public.reviews r ON r.id = i.review_id
    WHERE r.is_approved
      AND split_part(p_object_key, '/', 1) = r.user_id::text
      AND split_part(p_object_key, '/', 2) = r.id::text
      AND right(i.image_url, length('/media/v1/public/review-images/' || p_object_key))
          = '/media/v1/public/review-images/' || p_object_key
  )
$function$;

-- statement
REVOKE ALL ON FUNCTION public.kkmp_review_image_visible_v1(text) FROM PUBLIC;

-- statement
GRANT EXECUTE ON FUNCTION public.kkmp_review_image_visible_v1(text) TO anon, authenticated;
