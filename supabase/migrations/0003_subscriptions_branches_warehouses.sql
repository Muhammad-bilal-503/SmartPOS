-- 0003_subscriptions_branches_warehouses.sql
-- SmartPOS v1: Subscription plans, subscriptions, billing, branches, warehouses & member branch access.

-- 11. subscription_plans
CREATE TABLE public.subscription_plans (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  code TEXT NOT NULL UNIQUE,
  name TEXT NOT NULL,
  description TEXT NOT NULL DEFAULT '',
  price_pkr NUMERIC(14,2) NOT NULL CHECK (price_pkr >= 0),
  billing_cycle TEXT NOT NULL CHECK (billing_cycle IN ('monthly', 'annual')),
  max_branches INT NOT NULL CHECK (max_branches > 0),
  max_users INT NOT NULL CHECK (max_users > 0),
  max_products INT NOT NULL CHECK (max_products > 0),
  default_grace_days INT NOT NULL DEFAULT 7 CHECK (default_grace_days >= 0),
  is_active BOOLEAN NOT NULL DEFAULT true,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TRIGGER trg_subscription_plans_updated_at
  BEFORE UPDATE ON public.subscription_plans
  FOR EACH ROW EXECUTE FUNCTION app.set_updated_at();

INSERT INTO public.subscription_plans (code, name, description, price_pkr, billing_cycle, max_branches, max_users, max_products, default_grace_days)
VALUES
  ('starter_monthly', 'Starter Monthly', 'Single-branch retail POS & inventory', 3500.00, 'monthly', 1, 5, 2000, 7),
  ('growth_monthly', 'Growth Monthly', 'Multi-branch retail & wholesale POS', 8500.00, 'monthly', 5, 20, 15000, 7),
  ('enterprise_monthly', 'Enterprise Monthly', 'High-volume multi-branch & warehouse operations', 20000.00, 'monthly', 25, 100, 100000, 14)
ON CONFLICT (code) DO NOTHING;

-- 12. subscriptions
CREATE TABLE public.subscriptions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id UUID NOT NULL REFERENCES public.businesses(id) ON DELETE CASCADE,
  plan_id UUID NOT NULL REFERENCES public.subscription_plans(id) ON DELETE RESTRICT,
  status subscription_status NOT NULL DEFAULT 'trialing',
  current_period_start TIMESTAMPTZ NOT NULL DEFAULT now(),
  current_period_end TIMESTAMPTZ NOT NULL,
  trial_ends_at TIMESTAMPTZ,
  grace_ends_at TIMESTAMPTZ,
  cancel_at_period_end BOOLEAN NOT NULL DEFAULT false,
  canceled_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (business_id)
);

CREATE TRIGGER trg_subscriptions_updated_at
  BEFORE UPDATE ON public.subscriptions
  FOR EACH ROW EXECUTE FUNCTION app.set_updated_at();

-- 13. subscription_payments
CREATE TABLE public.subscription_payments (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id UUID NOT NULL REFERENCES public.businesses(id) ON DELETE CASCADE,
  subscription_id UUID NOT NULL REFERENCES public.subscriptions(id) ON DELETE RESTRICT,
  amount_pkr NUMERIC(14,2) NOT NULL CHECK (amount_pkr > 0),
  payment_channel TEXT NOT NULL CHECK (payment_channel IN ('jazzcash', 'easypaisa', 'bank_transfer', 'card', 'manual')),
  transaction_reference TEXT,
  status TEXT NOT NULL CHECK (status IN ('pending', 'verified', 'failed', 'refunded')),
  paid_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  recorded_by UUID REFERENCES public.profiles(id),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- 14. subscription_audit_logs
CREATE TABLE public.subscription_audit_logs (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id UUID NOT NULL REFERENCES public.businesses(id) ON DELETE CASCADE,
  subscription_id UUID NOT NULL REFERENCES public.subscriptions(id) ON DELETE CASCADE,
  actor_user_id UUID NOT NULL REFERENCES public.profiles(id),
  action TEXT NOT NULL,
  previous_status subscription_status,
  new_status subscription_status,
  previous_plan_id UUID REFERENCES public.subscription_plans(id),
  new_plan_id UUID REFERENCES public.subscription_plans(id),
  reason TEXT,
  metadata JSONB NOT NULL DEFAULT '{}'::jsonb,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- 15. branches
CREATE TABLE public.branches (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id UUID NOT NULL REFERENCES public.businesses(id) ON DELETE CASCADE,
  code TEXT NOT NULL,
  name TEXT NOT NULL CHECK (char_length(trim(name)) >= 1),
  phone TEXT,
  address TEXT,
  city TEXT,
  is_default BOOLEAN NOT NULL DEFAULT false,
  is_active BOOLEAN NOT NULL DEFAULT true,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (business_id, code),
  UNIQUE (business_id, id)
);

CREATE TRIGGER trg_branches_updated_at
  BEFORE UPDATE ON public.branches
  FOR EACH ROW EXECUTE FUNCTION app.set_updated_at();

-- Now safely attach default_branch_id FK on business_members
ALTER TABLE public.business_members
  ADD CONSTRAINT fk_business_members_default_branch
  FOREIGN KEY (business_id, default_branch_id)
  REFERENCES public.branches(business_id, id)
  ON DELETE SET NULL (default_branch_id);

-- 9 (from Section A). business_member_branches
CREATE TABLE public.business_member_branches (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id UUID NOT NULL REFERENCES public.businesses(id) ON DELETE CASCADE,
  member_id UUID NOT NULL,
  branch_id UUID NOT NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (business_id, member_id, branch_id),
  FOREIGN KEY (business_id, member_id) REFERENCES public.business_members(business_id, id) ON DELETE CASCADE,
  FOREIGN KEY (business_id, branch_id) REFERENCES public.branches(business_id, id) ON DELETE CASCADE
);

-- 16. warehouses
CREATE TABLE public.warehouses (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id UUID NOT NULL REFERENCES public.businesses(id) ON DELETE CASCADE,
  branch_id UUID,
  code TEXT NOT NULL,
  name TEXT NOT NULL CHECK (char_length(trim(name)) >= 1),
  is_default BOOLEAN NOT NULL DEFAULT false,
  is_active BOOLEAN NOT NULL DEFAULT true,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (business_id, code),
  UNIQUE (business_id, id),
  FOREIGN KEY (business_id, branch_id) REFERENCES public.branches(business_id, id) ON DELETE RESTRICT
);

CREATE TRIGGER trg_warehouses_updated_at
  BEFORE UPDATE ON public.warehouses
  FOR EACH ROW EXECUTE FUNCTION app.set_updated_at();
