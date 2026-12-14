-- Internal landing content is visible only to authenticated database sessions.
-- Existing Super Admin write policy remains unchanged. Anonymous users cannot read this key.
CREATE POLICY kkmp_web_landing_authenticated_read ON public.app_settings
  FOR SELECT TO kkmp_authenticated_permissions
  USING (key = 'kkmp_web_landing_v1');
