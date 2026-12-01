-- 0002_core_auth_and_tenants.sql
-- SmartPOS v1: Profiles, Platform Admins, Businesses, Roles, Permissions, Memberships & Invitations.

-- 1. profiles (mirrors auth.users)
CREATE TABLE public.profiles (
  id UUID PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
  full_name TEXT NOT NULL DEFAULT '',
  phone TEXT,
  avatar_url TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TRIGGER trg_profiles_updated_at
  BEFORE UPDATE ON public.profiles
  FOR EACH ROW EXECUTE FUNCTION app.set_updated_at();

-- Auto-create profile when a new auth user signs up
CREATE OR REPLACE FUNCTION app.handle_new_user()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
BEGIN
  INSERT INTO public.profiles (id, full_name, phone)
  VALUES (
    NEW.id,
    COALESCE(NEW.raw_user_meta_data ->> 'full_name', ''),
    NEW.phone
  )
  ON CONFLICT (id) DO NOTHING;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS on_auth_user_created ON auth.users;
CREATE TRIGGER on_auth_user_created
  AFTER INSERT ON auth.users
  FOR EACH ROW EXECUTE FUNCTION app.handle_new_user();

-- 2. platform_admins
CREATE TABLE public.platform_admins (
  user_id UUID PRIMARY KEY REFERENCES public.profiles(id) ON DELETE CASCADE,
  is_active BOOLEAN NOT NULL DEFAULT true,
  notes TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- 3. businesses
CREATE TABLE public.businesses (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  name TEXT NOT NULL CHECK (char_length(trim(name)) >= 2),
  slug TEXT UNIQUE,
  business_type TEXT NOT NULL CHECK (
    business_type IN ('grocery', 'supermarket', 'clothing', 'electronics', 'wholesale', 'general')
  ),
  owner_user_id UUID NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
  phone TEXT,
  email TEXT,
  ntn TEXT,
  strn TEXT,
  city TEXT,
  address TEXT,
  status business_status NOT NULL DEFAULT 'active',
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TRIGGER trg_businesses_updated_at
  BEFORE UPDATE ON public.businesses
  FOR EACH ROW EXECUTE FUNCTION app.set_updated_at();

-- Prevent direct owner_user_id mutation outside transfer_business_ownership()
CREATE OR REPLACE FUNCTION app.guard_business_owner_update()
RETURNS TRIGGER
LANGUAGE plpgsql
SET search_path = pg_catalog, public
AS $$
BEGIN
  IF NEW.owner_user_id IS DISTINCT FROM OLD.owner_user_id
     AND current_setting('app.allow_owner_transfer', true) IS DISTINCT FROM 'true' THEN
    RAISE EXCEPTION 'owner_user_id can only be changed via transfer_business_ownership()';
  END IF;
  RETURN NEW;
END;
$$;

CREATE TRIGGER trg_businesses_guard_owner
  BEFORE UPDATE ON public.businesses
  FOR EACH ROW EXECUTE FUNCTION app.guard_business_owner_update();

-- 4. business_settings
CREATE TABLE public.business_settings (
  business_id UUID PRIMARY KEY REFERENCES public.businesses(id) ON DELETE CASCADE,
  currency CHAR(3) NOT NULL DEFAULT 'PKR' CHECK (currency = 'PKR'),
  timezone TEXT NOT NULL DEFAULT 'Asia/Karachi',
  default_tax_rate NUMERIC(5,2) NOT NULL DEFAULT 0.00 CHECK (default_tax_rate >= 0 AND default_tax_rate <= 100),
  allow_negative_stock BOOLEAN NOT NULL DEFAULT false,
  low_stock_default_threshold NUMERIC(14,3) NOT NULL DEFAULT 5.000 CHECK (low_stock_default_threshold >= 0),
  receipt_header TEXT,
  receipt_footer TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TRIGGER trg_business_settings_updated_at
  BEFORE UPDATE ON public.business_settings
  FOR EACH ROW EXECUTE FUNCTION app.set_updated_at();

-- 5. roles (standardized on code TEXT PRIMARY KEY)
CREATE TABLE public.roles (
  code TEXT PRIMARY KEY CHECK (code IN ('owner', 'manager', 'cashier', 'inventory_staff')),
  name TEXT NOT NULL,
  description TEXT NOT NULL DEFAULT ''
);

-- 6. permissions
CREATE TABLE public.permissions (
  key TEXT PRIMARY KEY,
  module TEXT NOT NULL,
  description TEXT NOT NULL DEFAULT ''
);

-- 7. role_permissions
CREATE TABLE public.role_permissions (
  role_code TEXT NOT NULL REFERENCES public.roles(code) ON DELETE CASCADE,
  permission_key TEXT NOT NULL REFERENCES public.permissions(key) ON DELETE CASCADE,
  PRIMARY KEY (role_code, permission_key)
);

-- Seed system roles
INSERT INTO public.roles (code, name, description) VALUES
  ('owner', 'Owner', 'Full business access across all branches, billing, and settings'),
  ('manager', 'Manager', 'Branch/store operations, staff management (non-owner), voids, returns, and reports'),
  ('cashier', 'Cashier', 'POS sales, register shift operations, and payment collection'),
  ('inventory_staff', 'Inventory Staff', 'Catalog, purchases, stock adjustments, and warehouse transfers')
ON CONFLICT (code) DO NOTHING;

-- Seed granular permissions
INSERT INTO public.permissions (key, module, description) VALUES
  ('billing.view', 'billing', 'View subscription and billing history'),
  ('billing.manage', 'billing', 'Manage subscription upgrades/renewals'),
  ('settings.manage', 'settings', 'Manage business settings and payment methods'),
  ('fbr.manage', 'fbr', 'Manage FBR POS integration settings and tokens'),
  ('fbr.view', 'fbr', 'View FBR sync status and submission logs'),
  ('branches.manage', 'branches', 'Create and manage branches, warehouses, and registers'),
  ('staff.manage', 'staff', 'Invite and manage non-owner staff and branch assignments'),
  ('catalog.manage', 'catalog', 'Create and update categories, products, variants, UOMs, barcodes'),
  ('inventory.view', 'inventory', 'View inventory balances, batches, and stock movements'),
  ('inventory.adjust', 'inventory', 'Perform manual stock adjustments'),
  ('inventory.transfer', 'inventory', 'Create, dispatch, receive, and cancel stock transfers'),
  ('inventory.view_central', 'inventory', 'Access central warehouses with no branch_id'),
  ('purchases.view', 'purchases', 'View supplier purchases and purchase returns'),
  ('purchases.create', 'purchases', 'Record supplier purchases'),
  ('purchases.void', 'purchases', 'Void supplier purchases'),
  ('purchases.return', 'purchases', 'Create purchase returns to suppliers'),
  ('register.view', 'register', 'View register shifts and cash movements'),
  ('register.open_close', 'register', 'Open and close register shifts and generate Z-reports'),
  ('register.cash_movement', 'register', 'Record cash-in / cash-out drawer movements'),
  ('sales.view', 'sales', 'View sales and invoices'),
  ('sales.create', 'sales', 'Complete POS sales'),
  ('sales.discount_override', 'sales', 'Apply manual discounts during checkout'),
  ('sales.void', 'sales', 'Void completed sales'),
  ('sales.return', 'sales', 'Process sales returns and refunds'),
  ('parties.manage', 'parties', 'Create and edit customers and suppliers'),
  ('parties.view_ledger', 'parties', 'View customer and supplier khata/ledger entries'),
  ('payments.view', 'payments', 'View payment records'),
  ('payments.record', 'payments', 'Record customer/supplier payments and settlements'),
  ('expenses.view', 'expenses', 'View business expenses'),
  ('expenses.manage', 'expenses', 'Create and manage business expenses'),
  ('reports.view', 'reports', 'View business financial and operational reports'),
  ('audit.view', 'audit', 'View audit logs')
ON CONFLICT (key) DO NOTHING;

-- Seed role_permissions matrix
INSERT INTO public.role_permissions (role_code, permission_key)
SELECT 'owner', key FROM public.permissions
ON CONFLICT DO NOTHING;

INSERT INTO public.role_permissions (role_code, permission_key) VALUES
  ('manager', 'fbr.view'),
  ('manager', 'branches.manage'),
  ('manager', 'staff.manage'),
  ('manager', 'catalog.manage'),
  ('manager', 'inventory.view'),
  ('manager', 'inventory.adjust'),
  ('manager', 'inventory.transfer'),
  ('manager', 'purchases.view'),
  ('manager', 'purchases.create'),
  ('manager', 'purchases.void'),
  ('manager', 'purchases.return'),
  ('manager', 'register.view'),
  ('manager', 'register.open_close'),
  ('manager', 'register.cash_movement'),
  ('manager', 'sales.view'),
  ('manager', 'sales.create'),
  ('manager', 'sales.discount_override'),
  ('manager', 'sales.void'),
  ('manager', 'sales.return'),
  ('manager', 'parties.manage'),
  ('manager', 'parties.view_ledger'),
  ('manager', 'payments.view'),
  ('manager', 'payments.record'),
  ('manager', 'expenses.view'),
  ('manager', 'expenses.manage'),
  ('manager', 'reports.view'),
  ('manager', 'audit.view'),
  ('cashier', 'fbr.view'),
  ('cashier', 'inventory.view'),
  ('cashier', 'register.view'),
  ('cashier', 'register.open_close'),
  ('cashier', 'register.cash_movement'),
  ('cashier', 'sales.view'),
  ('cashier', 'sales.create'),
  ('cashier', 'parties.manage'),
  ('cashier', 'payments.view'),
  ('cashier', 'payments.record'),
  ('inventory_staff', 'catalog.manage'),
  ('inventory_staff', 'inventory.view'),
  ('inventory_staff', 'inventory.adjust'),
  ('inventory_staff', 'inventory.transfer'),
  ('inventory_staff', 'purchases.view'),
  ('inventory_staff', 'purchases.create'),
  ('inventory_staff', 'purchases.return')
ON CONFLICT DO NOTHING;

-- 8. business_members (default_branch_id FK added in 0003 after branches exists)
CREATE TABLE public.business_members (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id UUID NOT NULL REFERENCES public.businesses(id) ON DELETE CASCADE,
  user_id UUID NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  role_code TEXT NOT NULL REFERENCES public.roles(code),
  all_branches_access BOOLEAN NOT NULL DEFAULT false,
  default_branch_id UUID,
  status member_status NOT NULL DEFAULT 'active',
  invited_by UUID REFERENCES public.profiles(id),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (business_id, user_id),
  UNIQUE (business_id, id)
);

CREATE TRIGGER trg_business_members_updated_at
  BEFORE UPDATE ON public.business_members
  FOR EACH ROW EXECUTE FUNCTION app.set_updated_at();

-- Prevent self-role escalation and unauthorized owner modifications
CREATE OR REPLACE FUNCTION app.guard_business_member_changes()
RETURNS TRIGGER
LANGUAGE plpgsql
SET search_path = pg_catalog, public
AS $$
BEGIN
  IF TG_OP = 'UPDATE' THEN
    IF current_setting('app.allow_owner_transfer', true) = 'true' THEN
      RETURN NEW;
    END IF;

    IF OLD.user_id = auth.uid() AND (
      NEW.role_code IS DISTINCT FROM OLD.role_code
      OR NEW.status IS DISTINCT FROM OLD.status
      OR NEW.all_branches_access IS DISTINCT FROM OLD.all_branches_access
    ) THEN
      RAISE EXCEPTION 'Users cannot modify their own role, status, or branch scope';
    END IF;

    IF OLD.role_code = 'owner' AND (
      NEW.role_code IS DISTINCT FROM OLD.role_code
      OR NEW.status IS DISTINCT FROM OLD.status
    ) THEN
      RAISE EXCEPTION 'Owner membership cannot be modified directly; use transfer_business_ownership()';
    END IF;

    IF NEW.role_code = 'owner' AND OLD.role_code <> 'owner' THEN
      RAISE EXCEPTION 'Cannot promote a member to owner directly; use transfer_business_ownership()';
    END IF;

    RETURN NEW;
  ELSIF TG_OP = 'DELETE' THEN
    IF OLD.role_code = 'owner' THEN
      RAISE EXCEPTION 'Cannot delete the business owner membership';
    END IF;
    IF OLD.user_id = auth.uid() THEN
      RAISE EXCEPTION 'Users cannot remove their own membership';
    END IF;
    RETURN OLD;
  END IF;

  RETURN NULL;
END;
$$;

CREATE TRIGGER trg_business_members_guard
  BEFORE UPDATE OR DELETE ON public.business_members
  FOR EACH ROW EXECUTE FUNCTION app.guard_business_member_changes();

-- 9. business_invitations (9 of 51; business_member_branches is created in 0003 after branches)
CREATE TABLE public.business_invitations (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id UUID NOT NULL REFERENCES public.businesses(id) ON DELETE CASCADE,
  email TEXT,
  phone TEXT,
  role_code TEXT NOT NULL REFERENCES public.roles(code) CHECK (role_code <> 'owner'),
  branch_ids UUID[] NOT NULL DEFAULT '{}'::UUID[],
  all_branches_access BOOLEAN NOT NULL DEFAULT false,
  token_hash TEXT NOT NULL UNIQUE,
  expires_at TIMESTAMPTZ NOT NULL,
  accepted_at TIMESTAMPTZ,
  invited_by UUID NOT NULL REFERENCES public.profiles(id),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (email IS NOT NULL OR phone IS NOT NULL)
);
