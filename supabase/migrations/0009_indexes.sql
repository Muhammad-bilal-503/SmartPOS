-- 0009_indexes.sql
-- SmartPOS v1: Performance, unique partial, FEFO, and trigram search indexes.

-- Memberships & Branch Access
CREATE INDEX idx_business_members_user ON public.business_members (user_id, status);
CREATE INDEX idx_business_member_branches_branch ON public.business_member_branches (business_id, branch_id);

-- Subscriptions
CREATE INDEX idx_subscriptions_status_end ON public.subscriptions (status, current_period_end, grace_ends_at);
CREATE INDEX idx_subscription_audit_logs_biz ON public.subscription_audit_logs (business_id, created_at DESC);

-- Catalog, UOMs & Barcodes
CREATE INDEX idx_products_business_active ON public.products (business_id, is_active);
CREATE INDEX idx_products_name_trgm ON public.products USING gin (name gin_trgm_ops);
CREATE INDEX idx_product_variants_product ON public.product_variants (business_id, product_id);
CREATE INDEX idx_variant_barcodes_lookup ON public.variant_barcodes (business_id, barcode);
CREATE UNIQUE INDEX uq_variant_uoms_barcode ON public.variant_uoms (business_id, barcode) WHERE barcode IS NOT NULL;
CREATE UNIQUE INDEX uq_variant_uoms_single_base ON public.variant_uoms (business_id, variant_id) WHERE is_base_unit = true;

-- Inventory, FEFO Batches & Stock Transfers
CREATE INDEX idx_inventory_low_stock ON public.inventory_balances (business_id, warehouse_id, quantity_on_hand);
CREATE INDEX idx_batches_fefo ON public.inventory_batches (business_id, warehouse_id, variant_id, expiry_date ASC NULLS LAST, created_at ASC)
  WHERE available_quantity > 0 AND status = 'active';
CREATE INDEX idx_batches_expiry_alert ON public.inventory_batches (business_id, expiry_date)
  WHERE available_quantity > 0 AND expiry_date IS NOT NULL;
CREATE INDEX idx_stock_transfers_biz_status ON public.stock_transfers (business_id, status, created_at DESC);
CREATE INDEX idx_stock_movements_variant_date ON public.stock_movements (business_id, variant_id, created_at DESC);
CREATE INDEX idx_stock_movements_warehouse_date ON public.stock_movements (business_id, warehouse_id, created_at DESC);

-- Parties & Ledgers
CREATE INDEX idx_customers_name_trgm ON public.customers USING gin (name gin_trgm_ops);
CREATE INDEX idx_customers_phone ON public.customers (business_id, phone) WHERE phone IS NOT NULL;
CREATE INDEX idx_customer_ledger_date ON public.customer_ledger_entries (business_id, customer_id, created_at DESC);
CREATE INDEX idx_suppliers_name_trgm ON public.suppliers USING gin (name gin_trgm_ops);
CREATE INDEX idx_supplier_ledger_date ON public.supplier_ledger_entries (business_id, supplier_id, created_at DESC);

-- Cash Registers & Shifts
CREATE UNIQUE INDEX uq_register_one_open_shift ON public.register_shifts (business_id, register_id) WHERE status = 'open';
CREATE INDEX idx_register_shifts_branch_date ON public.register_shifts (business_id, branch_id, opened_at DESC);
CREATE INDEX idx_cash_movements_shift_date ON public.cash_movements (business_id, shift_id, created_at ASC);

-- Sales, Purchases, Payments & Returns
CREATE INDEX idx_sales_branch_date ON public.sales (business_id, branch_id, sold_at DESC);
CREATE INDEX idx_sales_unpaid ON public.sales (business_id, customer_id) WHERE payment_status IN ('unpaid', 'partial');
CREATE INDEX idx_sales_fbr_pending ON public.sales (business_id, branch_id, fbr_sync_status) WHERE fbr_sync_status IN ('pending', 'failed');
CREATE INDEX idx_sale_items_sale ON public.sale_items (business_id, sale_id);
CREATE INDEX idx_purchases_branch_date ON public.purchases (business_id, branch_id, purchased_at DESC);
CREATE INDEX idx_purchases_unpaid ON public.purchases (business_id, supplier_id) WHERE payment_status IN ('unpaid', 'partial');
CREATE INDEX idx_payments_branch_date ON public.payments (business_id, branch_id, paid_at DESC);
CREATE INDEX idx_sales_returns_sale ON public.sales_returns (business_id, sale_id);
CREATE INDEX idx_purchase_returns_purchase ON public.purchase_returns (business_id, purchase_id);

-- FBR Settings & Logs
CREATE UNIQUE INDEX uq_fbr_settings_scope ON public.fbr_integration_settings (business_id, COALESCE(branch_id, '00000000-0000-0000-0000-000000000000'::uuid));
CREATE INDEX idx_fbr_logs_sale ON public.fbr_submission_logs (business_id, sale_id, created_at DESC) WHERE sale_id IS NOT NULL;
CREATE INDEX idx_fbr_logs_return ON public.fbr_submission_logs (business_id, sales_return_id, created_at DESC) WHERE sales_return_id IS NOT NULL;

-- Expenses, Notifications & Audit Logs
CREATE INDEX idx_expenses_branch_date ON public.expenses (business_id, branch_id, expense_date DESC);
CREATE INDEX idx_notifications_unread ON public.notifications (business_id, user_id, created_at DESC) WHERE read_at IS NULL;
CREATE INDEX idx_audit_logs_branch_date ON public.audit_logs (business_id, branch_id, created_at DESC);
