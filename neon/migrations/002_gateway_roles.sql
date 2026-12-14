GRANT kkmp_authenticated_permissions TO authenticated WITH INHERIT TRUE, SET FALSE;

-- statement
GRANT anon TO authenticator WITH INHERIT FALSE, SET TRUE;

-- statement
CREATE ROLE kkmp_scheduler NOLOGIN NOINHERIT;

-- statement
GRANT USAGE ON SCHEMA public TO kkmp_scheduler;

-- statement
GRANT EXECUTE ON FUNCTION public.expire_unpaid_orders() TO kkmp_scheduler;

-- statement
GRANT kkmp_scheduler TO authenticator WITH INHERIT FALSE, SET TRUE;
