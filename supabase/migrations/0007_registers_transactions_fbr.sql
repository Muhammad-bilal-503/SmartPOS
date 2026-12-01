-- 0007_registers_transactions_fbr.sql
-- SmartPOS v1: Document Sequences, Payment Methods, Cash Registers/Shifts, Sales, Purchases, Returns, Payments, Stock Movements & FBR.

-- 34. document_sequences
CREATE TABLE public.document_sequences (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id UUID NOT NULL REFERENCES public.businesses(id) ON DELETE CASCADE,
  branch_id UUID NOT NULL,
  doc_type TEXT NOT NULL CHECK (doc_type IN ('invoice', 'purchase', 'sale_return', 'purchase_return', 'transfer', 'z_report')),
  prefix TEXT NOT NULL DEFAULT '',
  last_number BIGINT NOT NULL DEFAULT 0 CHECK (last_number >= 0),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (business_id, branch_id, doc_type),
  FOREIGN KEY (business_id, branch_id) REFERENCES public.branches(business_id, id) ON DELETE CASCADE
);

-- 35. payment_methods
CREATE TABLE public.payment_methods (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id UUID NOT NULL REFERENCES public.businesses(id) ON DELETE CASCADE,
  code TEXT NOT NULL,
  name TEXT NOT NULL,
  is_cash BOOLEAN NOT NULL DEFAULT false,
  is_active BOOLEAN NOT NULL DEFAULT true,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (business_id, code),
  UNIQUE (business_id, id)
);

CREATE TRIGGER trg_payment_methods_updated_at
  BEFORE UPDATE ON public.payment_methods
  FOR EACH ROW EXECUTE FUNCTION app.set_updated_at();

-- 31. cash_registers
CREATE TABLE public.cash_registers (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id UUID NOT NULL REFERENCES public.businesses(id) ON DELETE CASCADE,
  branch_id UUID NOT NULL,
  code TEXT NOT NULL,
  name TEXT NOT NULL CHECK (char_length(trim(name)) >= 1),
  is_active BOOLEAN NOT NULL DEFAULT true,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (business_id, branch_id, code),
  UNIQUE (business_id, branch_id, id),
  FOREIGN KEY (business_id, branch_id) REFERENCES public.branches(business_id, id) ON DELETE RESTRICT
);

CREATE TRIGGER trg_cash_registers_updated_at
  BEFORE UPDATE ON public.cash_registers
  FOR EACH ROW EXECUTE FUNCTION app.set_updated_at();

-- 32. register_shifts
CREATE TABLE public.register_shifts (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id UUID NOT NULL REFERENCES public.businesses(id) ON DELETE CASCADE,
  branch_id UUID NOT NULL,
  register_id UUID NOT NULL,
  opened_by UUID NOT NULL REFERENCES public.profiles(id),
  opened_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  opening_float NUMERIC(14,2) NOT NULL DEFAULT 0.00 CHECK (opening_float >= 0),
  closed_by UUID REFERENCES public.profiles(id),
  closed_at TIMESTAMPTZ,
  expected_closing_cash NUMERIC(14,2),
  actual_closing_cash NUMERIC(14,2),
  cash_difference NUMERIC(14,2),
  z_report_number TEXT,
  z_report_data JSONB,
  status TEXT NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'closed')),
  notes TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (business_id, branch_id, id),
  FOREIGN KEY (business_id, branch_id, register_id) REFERENCES public.cash_registers(business_id, branch_id, id) ON DELETE RESTRICT
);

CREATE TRIGGER trg_register_shifts_updated_at
  BEFORE UPDATE ON public.register_shifts
  FOR EACH ROW EXECUTE FUNCTION app.set_updated_at();

-- 33. cash_movements (Immutable)
CREATE TABLE public.cash_movements (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id UUID NOT NULL REFERENCES public.businesses(id) ON DELETE CASCADE,
  branch_id UUID NOT NULL,
  shift_id UUID NOT NULL,
  movement_type TEXT NOT NULL CHECK (movement_type IN ('opening_float', 'cash_sale', 'cash_refund', 'cash_in', 'cash_out', 'expense_payout')),
  amount_delta NUMERIC(14,2) NOT NULL CHECK (amount_delta <> 0),
  balance_after NUMERIC(14,2) NOT NULL,
  reference_type TEXT,
  reference_id UUID,
  notes TEXT,
  created_by UUID NOT NULL REFERENCES public.profiles(id),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  FOREIGN KEY (business_id, branch_id, shift_id) REFERENCES public.register_shifts(business_id, branch_id, id) ON DELETE RESTRICT
);

-- 36. sales
CREATE TABLE public.sales (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id UUID NOT NULL REFERENCES public.businesses(id) ON DELETE CASCADE,
  branch_id UUID NOT NULL,
  warehouse_id UUID NOT NULL,
  register_shift_id UUID,
  customer_id UUID,
  cashier_id UUID NOT NULL REFERENCES public.profiles(id),
  invoice_number TEXT NOT NULL,
  idempotency_key UUID NOT NULL,
  subtotal NUMERIC(14,2) NOT NULL CHECK (subtotal >= 0),
  discount_amount NUMERIC(14,2) NOT NULL DEFAULT 0.00 CHECK (discount_amount >= 0),
  tax_amount NUMERIC(14,2) NOT NULL DEFAULT 0.00 CHECK (tax_amount >= 0),
  total_amount NUMERIC(14,2) NOT NULL CHECK (total_amount >= 0),
  amount_paid NUMERIC(14,2) NOT NULL DEFAULT 0.00 CHECK (amount_paid >= 0),
  amount_due NUMERIC(14,2) GENERATED ALWAYS AS (GREATEST(total_amount - amount_paid, 0)) STORED,
  payment_status payment_status NOT NULL,
  status sale_status NOT NULL DEFAULT 'completed',
  fbr_invoice_number TEXT,
  fbr_qr_data TEXT,
  fbr_sync_status TEXT NOT NULL DEFAULT 'not_applicable' CHECK (fbr_sync_status IN ('not_applicable', 'pending', 'submitted', 'failed')),
  fbr_synced_at TIMESTAMPTZ,
  sold_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  notes TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (business_id, invoice_number),
  UNIQUE (business_id, idempotency_key),
  UNIQUE (business_id, id),
  UNIQUE (business_id, branch_id, id),
  FOREIGN KEY (business_id, branch_id) REFERENCES public.branches(business_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (business_id, warehouse_id) REFERENCES public.warehouses(business_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (business_id, branch_id, register_shift_id) REFERENCES public.register_shifts(business_id, branch_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (business_id, customer_id) REFERENCES public.customers(business_id, id) ON DELETE RESTRICT
);

CREATE TRIGGER trg_sales_updated_at
  BEFORE UPDATE ON public.sales
  FOR EACH ROW EXECUTE FUNCTION app.set_updated_at();

-- 37. sale_items
CREATE TABLE public.sale_items (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id UUID NOT NULL REFERENCES public.businesses(id) ON DELETE CASCADE,
  branch_id UUID NOT NULL,
  sale_id UUID NOT NULL,
  variant_id UUID NOT NULL,
  uom_id UUID,
  uom_name TEXT NOT NULL,
  conversion_factor NUMERIC(14,4) NOT NULL DEFAULT 1.0000 CHECK (conversion_factor > 0),
  product_name TEXT NOT NULL,
  variant_name TEXT NOT NULL,
  sku TEXT NOT NULL,
  quantity NUMERIC(14,3) NOT NULL CHECK (quantity > 0),
  base_quantity NUMERIC(14,3) NOT NULL CHECK (base_quantity > 0),
  unit_price NUMERIC(14,2) NOT NULL CHECK (unit_price >= 0),
  unit_cost NUMERIC(14,2) NOT NULL DEFAULT 0.00 CHECK (unit_cost >= 0),
  discount_amount NUMERIC(14,2) NOT NULL DEFAULT 0.00 CHECK (discount_amount >= 0),
  tax_amount NUMERIC(14,2) NOT NULL DEFAULT 0.00 CHECK (tax_amount >= 0),
  line_total NUMERIC(14,2) NOT NULL CHECK (line_total >= 0),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (business_id, id),
  FOREIGN KEY (business_id, branch_id, sale_id) REFERENCES public.sales(business_id, branch_id, id) ON DELETE CASCADE,
  FOREIGN KEY (business_id, variant_id) REFERENCES public.product_variants(business_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (business_id, uom_id) REFERENCES public.variant_uoms(business_id, id) ON DELETE RESTRICT
);

-- 38. sale_item_batch_allocations
CREATE TABLE public.sale_item_batch_allocations (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id UUID NOT NULL REFERENCES public.businesses(id) ON DELETE CASCADE,
  sale_item_id UUID NOT NULL,
  batch_id UUID NOT NULL,
  base_quantity NUMERIC(14,3) NOT NULL CHECK (base_quantity > 0),
  returned_base_quantity NUMERIC(14,3) NOT NULL DEFAULT 0.000 CHECK (returned_base_quantity >= 0 AND returned_base_quantity <= base_quantity),
  unit_cost NUMERIC(14,2) NOT NULL DEFAULT 0.00 CHECK (unit_cost >= 0),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (business_id, sale_item_id, batch_id),
  FOREIGN KEY (business_id, sale_item_id) REFERENCES public.sale_items(business_id, id) ON DELETE CASCADE,
  FOREIGN KEY (business_id, batch_id) REFERENCES public.inventory_batches(business_id, id) ON DELETE RESTRICT
);

-- 39. purchases
CREATE TABLE public.purchases (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id UUID NOT NULL REFERENCES public.businesses(id) ON DELETE CASCADE,
  branch_id UUID NOT NULL,
  warehouse_id UUID NOT NULL,
  supplier_id UUID NOT NULL,
  received_by UUID NOT NULL REFERENCES public.profiles(id),
  bill_number TEXT NOT NULL,
  supplier_invoice_number TEXT,
  idempotency_key UUID NOT NULL,
  subtotal NUMERIC(14,2) NOT NULL CHECK (subtotal >= 0),
  discount_amount NUMERIC(14,2) NOT NULL DEFAULT 0.00 CHECK (discount_amount >= 0),
  tax_amount NUMERIC(14,2) NOT NULL DEFAULT 0.00 CHECK (tax_amount >= 0),
  total_amount NUMERIC(14,2) NOT NULL CHECK (total_amount >= 0),
  amount_paid NUMERIC(14,2) NOT NULL DEFAULT 0.00 CHECK (amount_paid >= 0),
  amount_due NUMERIC(14,2) GENERATED ALWAYS AS (GREATEST(total_amount - amount_paid, 0)) STORED,
  payment_status payment_status NOT NULL,
  status purchase_status NOT NULL DEFAULT 'received',
  purchased_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  notes TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (business_id, bill_number),
  UNIQUE (business_id, idempotency_key),
  UNIQUE (business_id, id),
  UNIQUE (business_id, branch_id, id),
  FOREIGN KEY (business_id, branch_id) REFERENCES public.branches(business_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (business_id, warehouse_id) REFERENCES public.warehouses(business_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (business_id, supplier_id) REFERENCES public.suppliers(business_id, id) ON DELETE RESTRICT
);

CREATE TRIGGER trg_purchases_updated_at
  BEFORE UPDATE ON public.purchases
  FOR EACH ROW EXECUTE FUNCTION app.set_updated_at();

-- 40. purchase_items
CREATE TABLE public.purchase_items (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id UUID NOT NULL REFERENCES public.businesses(id) ON DELETE CASCADE,
  branch_id UUID NOT NULL,
  purchase_id UUID NOT NULL,
  variant_id UUID NOT NULL,
  uom_id UUID,
  uom_name TEXT NOT NULL,
  conversion_factor NUMERIC(14,4) NOT NULL DEFAULT 1.0000 CHECK (conversion_factor > 0),
  quantity NUMERIC(14,3) NOT NULL CHECK (quantity > 0),
  base_quantity NUMERIC(14,3) NOT NULL CHECK (base_quantity > 0),
  unit_cost NUMERIC(14,2) NOT NULL CHECK (unit_cost >= 0),
  tax_amount NUMERIC(14,2) NOT NULL DEFAULT 0.00 CHECK (tax_amount >= 0),
  line_total NUMERIC(14,2) NOT NULL CHECK (line_total >= 0),
  batch_number TEXT,
  expiry_date DATE,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (business_id, id),
  FOREIGN KEY (business_id, branch_id, purchase_id) REFERENCES public.purchases(business_id, branch_id, id) ON DELETE CASCADE,
  FOREIGN KEY (business_id, variant_id) REFERENCES public.product_variants(business_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (business_id, uom_id) REFERENCES public.variant_uoms(business_id, id) ON DELETE RESTRICT
);

-- Attach deferred FK from inventory_batches.purchase_item_id -> purchase_items
ALTER TABLE public.inventory_batches
  ADD CONSTRAINT fk_inventory_batches_purchase_item
  FOREIGN KEY (business_id, purchase_item_id)
  REFERENCES public.purchase_items(business_id, id)
  ON DELETE SET NULL (purchase_item_id);

-- 42. sales_returns
CREATE TABLE public.sales_returns (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id UUID NOT NULL REFERENCES public.businesses(id) ON DELETE CASCADE,
  branch_id UUID NOT NULL,
  warehouse_id UUID NOT NULL,
  sale_id UUID NOT NULL,
  register_shift_id UUID,
  customer_id UUID,
  return_number TEXT NOT NULL,
  idempotency_key UUID NOT NULL,
  total_refund NUMERIC(14,2) NOT NULL CHECK (total_refund >= 0),
  reason TEXT,
  fbr_invoice_number TEXT,
  fbr_qr_data TEXT,
  fbr_sync_status TEXT NOT NULL DEFAULT 'not_applicable' CHECK (fbr_sync_status IN ('not_applicable', 'pending', 'submitted', 'failed')),
  fbr_synced_at TIMESTAMPTZ,
  processed_by UUID NOT NULL REFERENCES public.profiles(id),
  returned_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (business_id, return_number),
  UNIQUE (business_id, idempotency_key),
  UNIQUE (business_id, id),
  UNIQUE (business_id, branch_id, id),
  FOREIGN KEY (business_id, branch_id) REFERENCES public.branches(business_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (business_id, warehouse_id) REFERENCES public.warehouses(business_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (business_id, branch_id, sale_id) REFERENCES public.sales(business_id, branch_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (business_id, branch_id, register_shift_id) REFERENCES public.register_shifts(business_id, branch_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (business_id, customer_id) REFERENCES public.customers(business_id, id) ON DELETE RESTRICT
);

-- 43. sales_return_items
CREATE TABLE public.sales_return_items (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id UUID NOT NULL REFERENCES public.businesses(id) ON DELETE CASCADE,
  branch_id UUID NOT NULL,
  sales_return_id UUID NOT NULL,
  sale_item_id UUID NOT NULL,
  variant_id UUID NOT NULL,
  batch_id UUID,
  uom_id UUID,
  quantity NUMERIC(14,3) NOT NULL CHECK (quantity > 0),
  base_quantity NUMERIC(14,3) NOT NULL CHECK (base_quantity > 0),
  restock BOOLEAN NOT NULL DEFAULT true,
  refund_amount NUMERIC(14,2) NOT NULL CHECK (refund_amount >= 0),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  FOREIGN KEY (business_id, branch_id, sales_return_id) REFERENCES public.sales_returns(business_id, branch_id, id) ON DELETE CASCADE,
  FOREIGN KEY (business_id, sale_item_id) REFERENCES public.sale_items(business_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (business_id, variant_id) REFERENCES public.product_variants(business_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (business_id, batch_id) REFERENCES public.inventory_batches(business_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (business_id, uom_id) REFERENCES public.variant_uoms(business_id, id) ON DELETE RESTRICT
);

-- 44. purchase_returns
CREATE TABLE public.purchase_returns (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id UUID NOT NULL REFERENCES public.businesses(id) ON DELETE CASCADE,
  branch_id UUID NOT NULL,
  warehouse_id UUID NOT NULL,
  purchase_id UUID NOT NULL,
  supplier_id UUID NOT NULL,
  return_number TEXT NOT NULL,
  idempotency_key UUID NOT NULL,
  total_credit NUMERIC(14,2) NOT NULL CHECK (total_credit >= 0),
  reason TEXT,
  processed_by UUID NOT NULL REFERENCES public.profiles(id),
  returned_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (business_id, return_number),
  UNIQUE (business_id, idempotency_key),
  UNIQUE (business_id, id),
  UNIQUE (business_id, branch_id, id),
  FOREIGN KEY (business_id, branch_id) REFERENCES public.branches(business_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (business_id, warehouse_id) REFERENCES public.warehouses(business_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (business_id, branch_id, purchase_id) REFERENCES public.purchases(business_id, branch_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (business_id, supplier_id) REFERENCES public.suppliers(business_id, id) ON DELETE RESTRICT
);

-- 45. purchase_return_items
CREATE TABLE public.purchase_return_items (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id UUID NOT NULL REFERENCES public.businesses(id) ON DELETE CASCADE,
  branch_id UUID NOT NULL,
  purchase_return_id UUID NOT NULL,
  purchase_item_id UUID NOT NULL,
  variant_id UUID NOT NULL,
  batch_id UUID,
  uom_id UUID,
  quantity NUMERIC(14,3) NOT NULL CHECK (quantity > 0),
  base_quantity NUMERIC(14,3) NOT NULL CHECK (base_quantity > 0),
  credit_amount NUMERIC(14,2) NOT NULL CHECK (credit_amount >= 0),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  FOREIGN KEY (business_id, branch_id, purchase_return_id) REFERENCES public.purchase_returns(business_id, branch_id, id) ON DELETE CASCADE,
  FOREIGN KEY (business_id, purchase_item_id) REFERENCES public.purchase_items(business_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (business_id, variant_id) REFERENCES public.product_variants(business_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (business_id, batch_id) REFERENCES public.inventory_batches(business_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (business_id, uom_id) REFERENCES public.variant_uoms(business_id, id) ON DELETE RESTRICT
);

-- 41. payments (Immutable, strict polymorphic combination CHECK)
CREATE TABLE public.payments (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id UUID NOT NULL REFERENCES public.businesses(id) ON DELETE CASCADE,
  branch_id UUID NOT NULL,
  payment_method_id UUID NOT NULL,
  register_shift_id UUID,
  direction TEXT NOT NULL CHECK (direction IN ('inbound', 'outbound')),
  sale_id UUID,
  purchase_id UUID,
  sales_return_id UUID,
  purchase_return_id UUID,
  customer_id UUID,
  supplier_id UUID,
  amount NUMERIC(14,2) NOT NULL CHECK (amount > 0),
  reference_number TEXT,
  idempotency_key UUID NOT NULL,
  paid_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  received_by UUID NOT NULL REFERENCES public.profiles(id),
  notes TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (business_id, idempotency_key),
  CHECK (
    (direction = 'inbound' AND (
      (sale_id IS NOT NULL AND purchase_id IS NULL AND sales_return_id IS NULL AND purchase_return_id IS NULL AND supplier_id IS NULL)
      OR (customer_id IS NOT NULL AND sale_id IS NULL AND purchase_id IS NULL AND sales_return_id IS NULL AND purchase_return_id IS NULL AND supplier_id IS NULL)
      OR (purchase_return_id IS NOT NULL AND sale_id IS NULL AND purchase_id IS NULL AND sales_return_id IS NULL AND customer_id IS NULL)
    ))
    OR
    (direction = 'outbound' AND (
      (purchase_id IS NOT NULL AND sale_id IS NULL AND sales_return_id IS NULL AND purchase_return_id IS NULL AND customer_id IS NULL)
      OR (supplier_id IS NOT NULL AND sale_id IS NULL AND purchase_id IS NULL AND sales_return_id IS NULL AND purchase_return_id IS NULL AND customer_id IS NULL)
      OR (sales_return_id IS NOT NULL AND sale_id IS NULL AND purchase_id IS NULL AND purchase_return_id IS NULL AND supplier_id IS NULL)
    ))
  ),
  FOREIGN KEY (business_id, branch_id) REFERENCES public.branches(business_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (business_id, payment_method_id) REFERENCES public.payment_methods(business_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (business_id, branch_id, register_shift_id) REFERENCES public.register_shifts(business_id, branch_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (business_id, branch_id, sale_id) REFERENCES public.sales(business_id, branch_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (business_id, branch_id, purchase_id) REFERENCES public.purchases(business_id, branch_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (business_id, branch_id, sales_return_id) REFERENCES public.sales_returns(business_id, branch_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (business_id, branch_id, purchase_return_id) REFERENCES public.purchase_returns(business_id, branch_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (business_id, customer_id) REFERENCES public.customers(business_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (business_id, supplier_id) REFERENCES public.suppliers(business_id, id) ON DELETE RESTRICT
);

-- 26. stock_movements (Immutable, created after all source transaction tables exist)
CREATE TABLE public.stock_movements (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id UUID NOT NULL REFERENCES public.businesses(id) ON DELETE CASCADE,
  warehouse_id UUID NOT NULL,
  variant_id UUID NOT NULL,
  batch_id UUID,
  uom_id UUID,
  movement_type stock_movement_type NOT NULL,
  transaction_quantity NUMERIC(14,3),
  base_quantity_delta NUMERIC(14,3) NOT NULL CHECK (base_quantity_delta <> 0),
  balance_after NUMERIC(14,3) NOT NULL,
  unit_cost NUMERIC(14,2),
  sale_id UUID,
  purchase_id UUID,
  sales_return_id UUID,
  purchase_return_id UUID,
  transfer_id UUID,
  notes TEXT,
  created_by UUID NOT NULL REFERENCES public.profiles(id),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (num_nonnulls(sale_id, purchase_id, sales_return_id, purchase_return_id, transfer_id) <= 1),
  FOREIGN KEY (business_id, warehouse_id) REFERENCES public.warehouses(business_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (business_id, variant_id) REFERENCES public.product_variants(business_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (business_id, batch_id) REFERENCES public.inventory_batches(business_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (business_id, uom_id) REFERENCES public.variant_uoms(business_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (business_id, sale_id) REFERENCES public.sales(business_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (business_id, purchase_id) REFERENCES public.purchases(business_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (business_id, sales_return_id) REFERENCES public.sales_returns(business_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (business_id, purchase_return_id) REFERENCES public.purchase_returns(business_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (business_id, transfer_id) REFERENCES public.stock_transfers(business_id, id) ON DELETE RESTRICT
);

-- 46. fbr_integration_settings (Supabase Vault backed)
CREATE TABLE public.fbr_integration_settings (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id UUID NOT NULL REFERENCES public.businesses(id) ON DELETE CASCADE,
  branch_id UUID,
  fbr_pos_id TEXT NOT NULL,
  environment TEXT NOT NULL DEFAULT 'sandbox' CHECK (environment IN ('sandbox', 'production')),
  is_enabled BOOLEAN NOT NULL DEFAULT false,
  ntn TEXT,
  strn TEXT,
  vault_secret_id UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  FOREIGN KEY (business_id, branch_id) REFERENCES public.branches(business_id, id) ON DELETE CASCADE
);

CREATE TRIGGER trg_fbr_integration_settings_updated_at
  BEFORE UPDATE ON public.fbr_integration_settings
  FOR EACH ROW EXECUTE FUNCTION app.set_updated_at();

-- 47. fbr_submission_logs (Immutable, exactly one of sale_id or sales_return_id)
CREATE TABLE public.fbr_submission_logs (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id UUID NOT NULL REFERENCES public.businesses(id) ON DELETE CASCADE,
  branch_id UUID NOT NULL,
  sale_id UUID,
  sales_return_id UUID,
  attempt_number INT NOT NULL DEFAULT 1 CHECK (attempt_number >= 1),
  request_payload JSONB NOT NULL,
  response_payload JSONB,
  http_status INT,
  fbr_invoice_number TEXT,
  status TEXT NOT NULL CHECK (status IN ('submitted', 'failed')),
  error_message TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (num_nonnulls(sale_id, sales_return_id) = 1),
  FOREIGN KEY (business_id, branch_id) REFERENCES public.branches(business_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (business_id, branch_id, sale_id) REFERENCES public.sales(business_id, branch_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (business_id, branch_id, sales_return_id) REFERENCES public.sales_returns(business_id, branch_id, id) ON DELETE RESTRICT
);
