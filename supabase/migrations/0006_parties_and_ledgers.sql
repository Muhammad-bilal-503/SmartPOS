-- 0006_parties_and_ledgers.sql
-- SmartPOS v1: Customers, Suppliers, and Immutable Khata / Balance Ledgers.

-- 27. customers
CREATE TABLE public.customers (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id UUID NOT NULL REFERENCES public.businesses(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (char_length(trim(name)) >= 1),
  phone TEXT,
  email TEXT,
  address TEXT,
  city TEXT,
  ntn TEXT,
  credit_limit NUMERIC(14,2) NOT NULL DEFAULT 0.00 CHECK (credit_limit >= 0),
  current_balance NUMERIC(14,2) NOT NULL DEFAULT 0.00,
  is_active BOOLEAN NOT NULL DEFAULT true,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (business_id, id)
);

CREATE TRIGGER trg_customers_updated_at
  BEFORE UPDATE ON public.customers
  FOR EACH ROW EXECUTE FUNCTION app.set_updated_at();

-- Protect current_balance from direct client edits (RPC-only)
CREATE OR REPLACE FUNCTION app.guard_party_balance_update()
RETURNS TRIGGER
LANGUAGE plpgsql
SET search_path = pg_catalog, public
AS $$
BEGIN
  IF NEW.current_balance IS DISTINCT FROM OLD.current_balance
     AND current_setting('app.allow_balance_mutation', true) IS DISTINCT FROM 'true' THEN
    RAISE EXCEPTION 'current_balance can only be updated by transactional RPCs';
  END IF;
  RETURN NEW;
END;
$$;

CREATE TRIGGER trg_customers_guard_balance
  BEFORE UPDATE ON public.customers
  FOR EACH ROW EXECUTE FUNCTION app.guard_party_balance_update();

-- 28. customer_ledger_entries (Immutable)
CREATE TABLE public.customer_ledger_entries (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id UUID NOT NULL REFERENCES public.businesses(id) ON DELETE CASCADE,
  customer_id UUID NOT NULL,
  entry_type TEXT NOT NULL CHECK (entry_type IN ('credit_sale', 'payment', 'sale_return', 'void_reversal', 'opening_balance', 'adjustment')),
  amount_delta NUMERIC(14,2) NOT NULL CHECK (amount_delta <> 0),
  balance_after NUMERIC(14,2) NOT NULL,
  reference_type TEXT NOT NULL,
  reference_id UUID NOT NULL,
  notes TEXT,
  created_by UUID NOT NULL REFERENCES public.profiles(id),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  FOREIGN KEY (business_id, customer_id) REFERENCES public.customers(business_id, id) ON DELETE RESTRICT
);

-- 29. suppliers
CREATE TABLE public.suppliers (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id UUID NOT NULL REFERENCES public.businesses(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (char_length(trim(name)) >= 1),
  contact_person TEXT,
  phone TEXT,
  email TEXT,
  address TEXT,
  city TEXT,
  ntn TEXT,
  payment_terms_days INT NOT NULL DEFAULT 0 CHECK (payment_terms_days >= 0),
  current_balance NUMERIC(14,2) NOT NULL DEFAULT 0.00,
  is_active BOOLEAN NOT NULL DEFAULT true,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (business_id, id)
);

CREATE TRIGGER trg_suppliers_updated_at
  BEFORE UPDATE ON public.suppliers
  FOR EACH ROW EXECUTE FUNCTION app.set_updated_at();

CREATE TRIGGER trg_suppliers_guard_balance
  BEFORE UPDATE ON public.suppliers
  FOR EACH ROW EXECUTE FUNCTION app.guard_party_balance_update();

-- 30. supplier_ledger_entries (Immutable)
CREATE TABLE public.supplier_ledger_entries (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id UUID NOT NULL REFERENCES public.businesses(id) ON DELETE CASCADE,
  supplier_id UUID NOT NULL,
  entry_type TEXT NOT NULL CHECK (entry_type IN ('credit_purchase', 'payment', 'purchase_return', 'void_reversal', 'opening_balance', 'adjustment')),
  amount_delta NUMERIC(14,2) NOT NULL CHECK (amount_delta <> 0),
  balance_after NUMERIC(14,2) NOT NULL,
  reference_type TEXT NOT NULL,
  reference_id UUID NOT NULL,
  notes TEXT,
  created_by UUID NOT NULL REFERENCES public.profiles(id),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  FOREIGN KEY (business_id, supplier_id) REFERENCES public.suppliers(business_id, id) ON DELETE RESTRICT
);
