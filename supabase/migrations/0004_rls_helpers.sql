-- 0004_rls_helpers.sql
-- SmartPOS v1: Hardened SECURITY DEFINER helper functions for RLS, branch isolation, and subscription enforcement.

-- 1. Is current user an active member of p_business_id?
CREATE OR REPLACE FUNCTION app.is_business_member(p_business_id UUID)
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
  SELECT EXISTS (
    SELECT 1
    FROM public.business_members bm
    WHERE bm.business_id = p_business_id
      AND bm.user_id = auth.uid()
      AND bm.status = 'active'
  );
$$;

-- 2. Is current user the active owner of p_business_id?
CREATE OR REPLACE FUNCTION app.is_business_owner(p_business_id UUID)
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
  SELECT EXISTS (
    SELECT 1
    FROM public.business_members bm
    WHERE bm.business_id = p_business_id
      AND bm.user_id = auth.uid()
      AND bm.status = 'active'
      AND bm.role_code = 'owner'
  );
$$;

-- 3. Does current user have a specific permission in p_business_id?
CREATE OR REPLACE FUNCTION app.has_permission(p_business_id UUID, p_permission TEXT)
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
  SELECT EXISTS (
    SELECT 1
    FROM public.business_members bm
    JOIN public.role_permissions rp ON rp.role_code = bm.role_code
    WHERE bm.business_id = p_business_id
      AND bm.user_id = auth.uid()
      AND bm.status = 'active'
      AND rp.permission_key = p_permission
  );
$$;

-- 4. Does current user have business-wide (all branches) access?
CREATE OR REPLACE FUNCTION app.has_business_wide_access(p_business_id UUID)
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
  SELECT EXISTS (
    SELECT 1
    FROM public.business_members bm
    WHERE bm.business_id = p_business_id
      AND bm.user_id = auth.uid()
      AND bm.status = 'active'
      AND (bm.role_code = 'owner' OR bm.all_branches_access = true)
  );
$$;

-- 5. Does current user have access to p_branch_id within p_business_id?
CREATE OR REPLACE FUNCTION app.has_branch_access(p_business_id UUID, p_branch_id UUID)
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
  SELECT EXISTS (
    SELECT 1
    FROM public.business_members bm
    WHERE bm.business_id = p_business_id
      AND bm.user_id = auth.uid()
      AND bm.status = 'active'
      AND (
        bm.role_code = 'owner'
        OR bm.all_branches_access = true
        OR EXISTS (
          SELECT 1
          FROM public.business_member_branches bmb
          WHERE bmb.business_id = p_business_id
            AND bmb.member_id = bm.id
            AND bmb.branch_id = p_branch_id
        )
      )
  );
$$;

-- 6. Does current user have access to p_warehouse_id within p_business_id?
CREATE OR REPLACE FUNCTION app.has_warehouse_access(p_business_id UUID, p_warehouse_id UUID)
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
  SELECT EXISTS (
    SELECT 1
    FROM public.warehouses w
    WHERE w.business_id = p_business_id
      AND w.id = p_warehouse_id
      AND (
        (w.branch_id IS NOT NULL AND app.has_branch_access(p_business_id, w.branch_id))
        OR (
          w.branch_id IS NULL
          AND (
            app.has_business_wide_access(p_business_id)
            OR app.has_permission(p_business_id, 'inventory.view_central')
          )
        )
      )
  );
$$;

-- 7. Is current user an active Platform Super Admin?
CREATE OR REPLACE FUNCTION app.is_platform_admin()
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
  SELECT EXISTS (
    SELECT 1
    FROM public.platform_admins pa
    WHERE pa.user_id = auth.uid()
      AND pa.is_active = true
  );
$$;

-- 8. Assert subscription is writable for normal operational mutations.
--    Expired/canceled subscriptions are NEVER writable regardless of current_period_end.
CREATE OR REPLACE FUNCTION app.assert_subscription_writable(p_business_id UUID)
RETURNS VOID
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_sub public.subscriptions%ROWTYPE;
  v_writable BOOLEAN := false;
BEGIN
  SELECT * INTO v_sub
  FROM public.subscriptions s
  WHERE s.business_id = p_business_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'No subscription found for business %', p_business_id
      USING ERRCODE = 'P0001';
  END IF;

  IF v_sub.status = 'trialing' THEN
    v_writable := (v_sub.trial_ends_at IS NOT NULL AND v_sub.trial_ends_at > now());
  ELSIF v_sub.status = 'active' THEN
    v_writable := (v_sub.current_period_end > now());
  ELSIF v_sub.status = 'grace_period' THEN
    v_writable := (v_sub.grace_ends_at IS NOT NULL AND v_sub.grace_ends_at > now());
  ELSE
    -- 'expired' or 'canceled'
    v_writable := false;
  END IF;

  IF NOT v_writable THEN
    RAISE EXCEPTION 'Subscription is % or past its active/grace period. New operational writes are disabled; read-only, returns, voids, settlements, and shift closing remain permitted.', v_sub.status
      USING ERRCODE = 'P0001';
  END IF;
END;
$$;

REVOKE ALL ON FUNCTION app.is_business_member(UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION app.is_business_owner(UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION app.has_permission(UUID, TEXT) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION app.has_business_wide_access(UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION app.has_branch_access(UUID, UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION app.has_warehouse_access(UUID, UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION app.is_platform_admin() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION app.assert_subscription_writable(UUID) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION app.is_business_member(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION app.is_business_owner(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION app.has_permission(UUID, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION app.has_business_wide_access(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION app.has_branch_access(UUID, UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION app.has_warehouse_access(UUID, UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION app.is_platform_admin() TO authenticated;
GRANT EXECUTE ON FUNCTION app.assert_subscription_writable(UUID) TO authenticated;
