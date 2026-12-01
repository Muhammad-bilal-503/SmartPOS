-- 0010_rls_policies.sql
-- SmartPOS v1: Enable & Force Row-Level Security across all 51 tables.

-- Enable & Force RLS on every table
ALTER TABLE public.profiles ENABLE ROW LEVEL SECURITY; ALTER TABLE public.profiles FORCE ROW LEVEL SECURITY;
ALTER TABLE public.platform_admins ENABLE ROW LEVEL SECURITY; ALTER TABLE public.platform_admins FORCE ROW LEVEL SECURITY;
ALTER TABLE public.businesses ENABLE ROW LEVEL SECURITY; ALTER TABLE public.businesses FORCE ROW LEVEL SECURITY;
ALTER TABLE public.business_settings ENABLE ROW LEVEL SECURITY; ALTER TABLE public.business_settings FORCE ROW LEVEL SECURITY;
ALTER TABLE public.roles ENABLE ROW LEVEL SECURITY; ALTER TABLE public.roles FORCE ROW LEVEL SECURITY;
ALTER TABLE public.permissions ENABLE ROW LEVEL SECURITY; ALTER TABLE public.permissions FORCE ROW LEVEL SECURITY;
ALTER TABLE public.role_permissions ENABLE ROW LEVEL SECURITY; ALTER TABLE public.role_permissions FORCE ROW LEVEL SECURITY;
ALTER TABLE public.business_members ENABLE ROW LEVEL SECURITY; ALTER TABLE public.business_members FORCE ROW LEVEL SECURITY;
ALTER TABLE public.business_member_branches ENABLE ROW LEVEL SECURITY; ALTER TABLE public.business_member_branches FORCE ROW LEVEL SECURITY;
ALTER TABLE public.business_invitations ENABLE ROW LEVEL SECURITY; ALTER TABLE public.business_invitations FORCE ROW LEVEL SECURITY;
ALTER TABLE public.subscription_plans ENABLE ROW LEVEL SECURITY; ALTER TABLE public.subscription_plans FORCE ROW LEVEL SECURITY;
ALTER TABLE public.subscriptions ENABLE ROW LEVEL SECURITY; ALTER TABLE public.subscriptions FORCE ROW LEVEL SECURITY;
ALTER TABLE public.subscription_payments ENABLE ROW LEVEL SECURITY; ALTER TABLE public.subscription_payments FORCE ROW LEVEL SECURITY;
ALTER TABLE public.subscription_audit_logs ENABLE ROW LEVEL SECURITY; ALTER TABLE public.subscription_audit_logs FORCE ROW LEVEL SECURITY;
ALTER TABLE public.branches ENABLE ROW LEVEL SECURITY; ALTER TABLE public.branches FORCE ROW LEVEL SECURITY;
ALTER TABLE public.warehouses ENABLE ROW LEVEL SECURITY; ALTER TABLE public.warehouses FORCE ROW LEVEL SECURITY;
ALTER TABLE public.categories ENABLE ROW LEVEL SECURITY; ALTER TABLE public.categories FORCE ROW LEVEL SECURITY;
ALTER TABLE public.products ENABLE ROW LEVEL SECURITY; ALTER TABLE public.products FORCE ROW LEVEL SECURITY;
ALTER TABLE public.product_variants ENABLE ROW LEVEL SECURITY; ALTER TABLE public.product_variants FORCE ROW LEVEL SECURITY;
ALTER TABLE public.variant_uoms ENABLE ROW LEVEL SECURITY; ALTER TABLE public.variant_uoms FORCE ROW LEVEL SECURITY;
ALTER TABLE public.variant_barcodes ENABLE ROW LEVEL SECURITY; ALTER TABLE public.variant_barcodes FORCE ROW LEVEL SECURITY;
ALTER TABLE public.inventory_balances ENABLE ROW LEVEL SECURITY; ALTER TABLE public.inventory_balances FORCE ROW LEVEL SECURITY;
ALTER TABLE public.inventory_batches ENABLE ROW LEVEL SECURITY; ALTER TABLE public.inventory_batches FORCE ROW LEVEL SECURITY;
ALTER TABLE public.stock_transfers ENABLE ROW LEVEL SECURITY; ALTER TABLE public.stock_transfers FORCE ROW LEVEL SECURITY;
ALTER TABLE public.stock_transfer_items ENABLE ROW LEVEL SECURITY; ALTER TABLE public.stock_transfer_items FORCE ROW LEVEL SECURITY;
ALTER TABLE public.stock_movements ENABLE ROW LEVEL SECURITY; ALTER TABLE public.stock_movements FORCE ROW LEVEL SECURITY;
ALTER TABLE public.customers ENABLE ROW LEVEL SECURITY; ALTER TABLE public.customers FORCE ROW LEVEL SECURITY;
ALTER TABLE public.customer_ledger_entries ENABLE ROW LEVEL SECURITY; ALTER TABLE public.customer_ledger_entries FORCE ROW LEVEL SECURITY;
ALTER TABLE public.suppliers ENABLE ROW LEVEL SECURITY; ALTER TABLE public.suppliers FORCE ROW LEVEL SECURITY;
ALTER TABLE public.supplier_ledger_entries ENABLE ROW LEVEL SECURITY; ALTER TABLE public.supplier_ledger_entries FORCE ROW LEVEL SECURITY;
ALTER TABLE public.cash_registers ENABLE ROW LEVEL SECURITY; ALTER TABLE public.cash_registers FORCE ROW LEVEL SECURITY;
ALTER TABLE public.register_shifts ENABLE ROW LEVEL SECURITY; ALTER TABLE public.register_shifts FORCE ROW LEVEL SECURITY;
ALTER TABLE public.cash_movements ENABLE ROW LEVEL SECURITY; ALTER TABLE public.cash_movements FORCE ROW LEVEL SECURITY;
ALTER TABLE public.document_sequences ENABLE ROW LEVEL SECURITY; ALTER TABLE public.document_sequences FORCE ROW LEVEL SECURITY;
ALTER TABLE public.payment_methods ENABLE ROW LEVEL SECURITY; ALTER TABLE public.payment_methods FORCE ROW LEVEL SECURITY;
ALTER TABLE public.sales ENABLE ROW LEVEL SECURITY; ALTER TABLE public.sales FORCE ROW LEVEL SECURITY;
ALTER TABLE public.sale_items ENABLE ROW LEVEL SECURITY; ALTER TABLE public.sale_items FORCE ROW LEVEL SECURITY;
ALTER TABLE public.sale_item_batch_allocations ENABLE ROW LEVEL SECURITY; ALTER TABLE public.sale_item_batch_allocations FORCE ROW LEVEL SECURITY;
ALTER TABLE public.purchases ENABLE ROW LEVEL SECURITY; ALTER TABLE public.purchases FORCE ROW LEVEL SECURITY;
ALTER TABLE public.purchase_items ENABLE ROW LEVEL SECURITY; ALTER TABLE public.purchase_items FORCE ROW LEVEL SECURITY;
ALTER TABLE public.payments ENABLE ROW LEVEL SECURITY; ALTER TABLE public.payments FORCE ROW LEVEL SECURITY;
ALTER TABLE public.sales_returns ENABLE ROW LEVEL SECURITY; ALTER TABLE public.sales_returns FORCE ROW LEVEL SECURITY;
ALTER TABLE public.sales_return_items ENABLE ROW LEVEL SECURITY; ALTER TABLE public.sales_return_items FORCE ROW LEVEL SECURITY;
ALTER TABLE public.purchase_returns ENABLE ROW LEVEL SECURITY; ALTER TABLE public.purchase_returns FORCE ROW LEVEL SECURITY;
ALTER TABLE public.purchase_return_items ENABLE ROW LEVEL SECURITY; ALTER TABLE public.purchase_return_items FORCE ROW LEVEL SECURITY;
ALTER TABLE public.fbr_integration_settings ENABLE ROW LEVEL SECURITY; ALTER TABLE public.fbr_integration_settings FORCE ROW LEVEL SECURITY;
ALTER TABLE public.fbr_submission_logs ENABLE ROW LEVEL SECURITY; ALTER TABLE public.fbr_submission_logs FORCE ROW LEVEL SECURITY;
ALTER TABLE public.expense_categories ENABLE ROW LEVEL SECURITY; ALTER TABLE public.expense_categories FORCE ROW LEVEL SECURITY;
ALTER TABLE public.expenses ENABLE ROW LEVEL SECURITY; ALTER TABLE public.expenses FORCE ROW LEVEL SECURITY;
ALTER TABLE public.notifications ENABLE ROW LEVEL SECURITY; ALTER TABLE public.notifications FORCE ROW LEVEL SECURITY;
ALTER TABLE public.audit_logs ENABLE ROW LEVEL SECURITY; ALTER TABLE public.audit_logs FORCE ROW LEVEL SECURITY;

-- 1. profiles
CREATE POLICY profiles_select ON public.profiles FOR SELECT TO authenticated
  USING (
    id = auth.uid()
    OR EXISTS (
      SELECT 1 FROM public.business_members bm1
      JOIN public.business_members bm2 ON bm1.business_id = bm2.business_id
      WHERE bm1.user_id = auth.uid() AND bm1.status = 'active'
        AND bm2.user_id = profiles.id AND bm2.status = 'active'
    )
  );
CREATE POLICY profiles_update ON public.profiles FOR UPDATE TO authenticated
  USING (id = auth.uid()) WITH CHECK (id = auth.uid());

-- 2. platform_admins
CREATE POLICY platform_admins_select ON public.platform_admins FOR SELECT TO authenticated
  USING (user_id = auth.uid());

-- 3. businesses & 4. business_settings
CREATE POLICY businesses_select ON public.businesses FOR SELECT TO authenticated
  USING (app.is_business_member(id));
CREATE POLICY businesses_update ON public.businesses FOR UPDATE TO authenticated
  USING (app.has_permission(id, 'settings.manage'))
  WITH CHECK (app.has_permission(id, 'settings.manage'));

CREATE POLICY business_settings_select ON public.business_settings FOR SELECT TO authenticated
  USING (app.is_business_member(business_id));
CREATE POLICY business_settings_update ON public.business_settings FOR UPDATE TO authenticated
  USING (app.has_permission(business_id, 'settings.manage'))
  WITH CHECK (app.has_permission(business_id, 'settings.manage'));

-- 5-7. roles, permissions, role_permissions
CREATE POLICY roles_select ON public.roles FOR SELECT TO authenticated USING (auth.uid() IS NOT NULL);
CREATE POLICY permissions_select ON public.permissions FOR SELECT TO authenticated USING (auth.uid() IS NOT NULL);
CREATE POLICY role_permissions_select ON public.role_permissions FOR SELECT TO authenticated USING (auth.uid() IS NOT NULL);

-- 8. business_members
CREATE POLICY business_members_select ON public.business_members FOR SELECT TO authenticated
  USING (app.is_business_member(business_id));
CREATE POLICY business_members_insert ON public.business_members FOR INSERT TO authenticated
  WITH CHECK (app.has_permission(business_id, 'staff.manage') AND role_code <> 'owner');
CREATE POLICY business_members_update ON public.business_members FOR UPDATE TO authenticated
  USING (app.has_permission(business_id, 'staff.manage'))
  WITH CHECK (app.has_permission(business_id, 'staff.manage') AND role_code <> 'owner');
CREATE POLICY business_members_delete ON public.business_members FOR DELETE TO authenticated
  USING (app.has_permission(business_id, 'staff.manage') AND role_code <> 'owner' AND user_id <> auth.uid());

-- 9. business_member_branches
CREATE POLICY bmb_select ON public.business_member_branches FOR SELECT TO authenticated
  USING (app.is_business_member(business_id));
CREATE POLICY bmb_insert ON public.business_member_branches FOR INSERT TO authenticated
  WITH CHECK (app.has_permission(business_id, 'staff.manage'));
CREATE POLICY bmb_delete ON public.business_member_branches FOR DELETE TO authenticated
  USING (app.has_permission(business_id, 'staff.manage'));

-- 10. business_invitations
CREATE POLICY invitations_all ON public.business_invitations FOR ALL TO authenticated
  USING (app.has_permission(business_id, 'staff.manage'))
  WITH CHECK (app.has_permission(business_id, 'staff.manage') AND role_code <> 'owner');

-- 11-14. Subscriptions
CREATE POLICY sub_plans_select ON public.subscription_plans FOR SELECT TO authenticated
  USING (auth.uid() IS NOT NULL AND is_active = true);
CREATE POLICY subscriptions_select ON public.subscriptions FOR SELECT TO authenticated
  USING (app.has_permission(business_id, 'billing.view') OR app.is_platform_admin());
CREATE POLICY sub_payments_select ON public.subscription_payments FOR SELECT TO authenticated
  USING (app.has_permission(business_id, 'billing.view') OR app.is_platform_admin());
CREATE POLICY sub_audit_select ON public.subscription_audit_logs FOR SELECT TO authenticated
  USING (app.has_permission(business_id, 'billing.view') OR app.is_platform_admin());

-- 15. branches & 16. warehouses
CREATE POLICY branches_select ON public.branches FOR SELECT TO authenticated
  USING (app.has_branch_access(business_id, id));
CREATE POLICY branches_insert ON public.branches FOR INSERT TO authenticated
  WITH CHECK (app.has_permission(business_id, 'branches.manage'));
CREATE POLICY branches_update ON public.branches FOR UPDATE TO authenticated
  USING (app.has_permission(business_id, 'branches.manage'))
  WITH CHECK (app.has_permission(business_id, 'branches.manage'));

CREATE POLICY warehouses_select ON public.warehouses FOR SELECT TO authenticated
  USING (app.has_warehouse_access(business_id, id));
CREATE POLICY warehouses_insert ON public.warehouses FOR INSERT TO authenticated
  WITH CHECK (app.has_permission(business_id, 'branches.manage'));
CREATE POLICY warehouses_update ON public.warehouses FOR UPDATE TO authenticated
  USING (app.has_permission(business_id, 'branches.manage'))
  WITH CHECK (app.has_permission(business_id, 'branches.manage'));

-- 17-21. Catalog
CREATE POLICY categories_select ON public.categories FOR SELECT TO authenticated USING (app.is_business_member(business_id));
CREATE POLICY categories_write ON public.categories FOR INSERT TO authenticated WITH CHECK (app.has_permission(business_id, 'catalog.manage'));
CREATE POLICY categories_update ON public.categories FOR UPDATE TO authenticated
  USING (app.has_permission(business_id, 'catalog.manage')) WITH CHECK (app.has_permission(business_id, 'catalog.manage'));

CREATE POLICY products_select ON public.products FOR SELECT TO authenticated USING (app.is_business_member(business_id));
CREATE POLICY products_write ON public.products FOR INSERT TO authenticated WITH CHECK (app.has_permission(business_id, 'catalog.manage'));
CREATE POLICY products_update ON public.products FOR UPDATE TO authenticated
  USING (app.has_permission(business_id, 'catalog.manage')) WITH CHECK (app.has_permission(business_id, 'catalog.manage'));

CREATE POLICY variants_select ON public.product_variants FOR SELECT TO authenticated USING (app.is_business_member(business_id));
CREATE POLICY variants_write ON public.product_variants FOR INSERT TO authenticated WITH CHECK (app.has_permission(business_id, 'catalog.manage'));
CREATE POLICY variants_update ON public.product_variants FOR UPDATE TO authenticated
  USING (app.has_permission(business_id, 'catalog.manage')) WITH CHECK (app.has_permission(business_id, 'catalog.manage'));

CREATE POLICY uoms_select ON public.variant_uoms FOR SELECT TO authenticated USING (app.is_business_member(business_id));
CREATE POLICY uoms_write ON public.variant_uoms FOR INSERT TO authenticated WITH CHECK (app.has_permission(business_id, 'catalog.manage'));
CREATE POLICY uoms_update ON public.variant_uoms FOR UPDATE TO authenticated
  USING (app.has_permission(business_id, 'catalog.manage')) WITH CHECK (app.has_permission(business_id, 'catalog.manage'));

CREATE POLICY barcodes_select ON public.variant_barcodes FOR SELECT TO authenticated USING (app.is_business_member(business_id));
CREATE POLICY barcodes_write ON public.variant_barcodes FOR INSERT TO authenticated WITH CHECK (app.has_permission(business_id, 'catalog.manage'));
CREATE POLICY barcodes_update ON public.variant_barcodes FOR UPDATE TO authenticated
  USING (app.has_permission(business_id, 'catalog.manage')) WITH CHECK (app.has_permission(business_id, 'catalog.manage'));

-- 22-26. Inventory, Batches, Transfers & Movements (read via RLS; writes via atomic RPCs)
CREATE POLICY inv_balances_select ON public.inventory_balances FOR SELECT TO authenticated
  USING (app.has_warehouse_access(business_id, warehouse_id));
CREATE POLICY inv_batches_select ON public.inventory_batches FOR SELECT TO authenticated
  USING (app.has_warehouse_access(business_id, warehouse_id));
CREATE POLICY stock_transfers_select ON public.stock_transfers FOR SELECT TO authenticated
  USING (
    app.has_permission(business_id, 'inventory.view')
    AND (app.has_warehouse_access(business_id, source_warehouse_id) OR app.has_warehouse_access(business_id, destination_warehouse_id))
  );
CREATE POLICY stock_transfer_items_select ON public.stock_transfer_items FOR SELECT TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM public.stock_transfers st
      WHERE st.business_id = stock_transfer_items.business_id
        AND st.id = stock_transfer_items.transfer_id
        AND app.has_permission(st.business_id, 'inventory.view')
        AND (app.has_warehouse_access(st.business_id, st.source_warehouse_id) OR app.has_warehouse_access(st.business_id, st.destination_warehouse_id))
    )
  );
CREATE POLICY stock_movements_select ON public.stock_movements FOR SELECT TO authenticated
  USING (app.has_permission(business_id, 'inventory.view') AND app.has_warehouse_access(business_id, warehouse_id));

-- 27-30. Parties & Ledgers
CREATE POLICY customers_select ON public.customers FOR SELECT TO authenticated USING (app.is_business_member(business_id));
CREATE POLICY customers_insert ON public.customers FOR INSERT TO authenticated WITH CHECK (app.has_permission(business_id, 'parties.manage'));
CREATE POLICY customers_update ON public.customers FOR UPDATE TO authenticated
  USING (app.has_permission(business_id, 'parties.manage')) WITH CHECK (app.has_permission(business_id, 'parties.manage'));
CREATE POLICY customer_ledger_select ON public.customer_ledger_entries FOR SELECT TO authenticated
  USING (app.has_permission(business_id, 'parties.view_ledger'));

CREATE POLICY suppliers_select ON public.suppliers FOR SELECT TO authenticated USING (app.is_business_member(business_id));
CREATE POLICY suppliers_insert ON public.suppliers FOR INSERT TO authenticated WITH CHECK (app.has_permission(business_id, 'parties.manage'));
CREATE POLICY suppliers_update ON public.suppliers FOR UPDATE TO authenticated
  USING (app.has_permission(business_id, 'parties.manage')) WITH CHECK (app.has_permission(business_id, 'parties.manage'));
CREATE POLICY supplier_ledger_select ON public.supplier_ledger_entries FOR SELECT TO authenticated
  USING (app.has_permission(business_id, 'parties.view_ledger'));

-- 31-35. Registers, Shifts, Cash Movements, Sequences & Payment Methods
CREATE POLICY cash_registers_select ON public.cash_registers FOR SELECT TO authenticated
  USING (app.has_branch_access(business_id, branch_id));
CREATE POLICY cash_registers_insert ON public.cash_registers FOR INSERT TO authenticated
  WITH CHECK (app.has_permission(business_id, 'branches.manage'));
CREATE POLICY cash_registers_update ON public.cash_registers FOR UPDATE TO authenticated
  USING (app.has_permission(business_id, 'branches.manage')) WITH CHECK (app.has_permission(business_id, 'branches.manage'));

CREATE POLICY register_shifts_select ON public.register_shifts FOR SELECT TO authenticated
  USING (app.has_permission(business_id, 'register.view') AND app.has_branch_access(business_id, branch_id));
CREATE POLICY cash_movements_select ON public.cash_movements FOR SELECT TO authenticated
  USING (app.has_permission(business_id, 'register.view') AND app.has_branch_access(business_id, branch_id));

CREATE POLICY doc_seq_select ON public.document_sequences FOR SELECT TO authenticated
  USING (app.has_branch_access(business_id, branch_id));

CREATE POLICY payment_methods_select ON public.payment_methods FOR SELECT TO authenticated
  USING (app.is_business_member(business_id));
CREATE POLICY payment_methods_insert ON public.payment_methods FOR INSERT TO authenticated
  WITH CHECK (app.has_permission(business_id, 'settings.manage'));
CREATE POLICY payment_methods_update ON public.payment_methods FOR UPDATE TO authenticated
  USING (app.has_permission(business_id, 'settings.manage')) WITH CHECK (app.has_permission(business_id, 'settings.manage'));

-- 36-45. Sales, Purchases, Payments, Returns (branch-scoped SELECT; writes via atomic RPCs)
CREATE POLICY sales_select ON public.sales FOR SELECT TO authenticated
  USING (app.has_permission(business_id, 'sales.view') AND app.has_branch_access(business_id, branch_id));
CREATE POLICY sale_items_select ON public.sale_items FOR SELECT TO authenticated
  USING (app.has_permission(business_id, 'sales.view') AND app.has_branch_access(business_id, branch_id));
CREATE POLICY sale_batch_alloc_select ON public.sale_item_batch_allocations FOR SELECT TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM public.sale_items si
      WHERE si.business_id = sale_item_batch_allocations.business_id
        AND si.id = sale_item_batch_allocations.sale_item_id
        AND app.has_permission(si.business_id, 'sales.view')
        AND app.has_branch_access(si.business_id, si.branch_id)
    )
  );

CREATE POLICY purchases_select ON public.purchases FOR SELECT TO authenticated
  USING (app.has_permission(business_id, 'purchases.view') AND app.has_branch_access(business_id, branch_id));
CREATE POLICY purchase_items_select ON public.purchase_items FOR SELECT TO authenticated
  USING (app.has_permission(business_id, 'purchases.view') AND app.has_branch_access(business_id, branch_id));

CREATE POLICY payments_select ON public.payments FOR SELECT TO authenticated
  USING (app.has_permission(business_id, 'payments.view') AND app.has_branch_access(business_id, branch_id));

CREATE POLICY sales_returns_select ON public.sales_returns FOR SELECT TO authenticated
  USING (app.has_permission(business_id, 'sales.return') AND app.has_branch_access(business_id, branch_id));
CREATE POLICY sales_return_items_select ON public.sales_return_items FOR SELECT TO authenticated
  USING (app.has_permission(business_id, 'sales.return') AND app.has_branch_access(business_id, branch_id));

CREATE POLICY purchase_returns_select ON public.purchase_returns FOR SELECT TO authenticated
  USING (app.has_permission(business_id, 'purchases.return') AND app.has_branch_access(business_id, branch_id));
CREATE POLICY purchase_return_items_select ON public.purchase_return_items FOR SELECT TO authenticated
  USING (app.has_permission(business_id, 'purchases.return') AND app.has_branch_access(business_id, branch_id));

-- 46-47. FBR
CREATE POLICY fbr_settings_select ON public.fbr_integration_settings FOR SELECT TO authenticated
  USING (app.has_permission(business_id, 'fbr.manage') AND (branch_id IS NULL OR app.has_branch_access(business_id, branch_id)));
CREATE POLICY fbr_settings_insert ON public.fbr_integration_settings FOR INSERT TO authenticated
  WITH CHECK (app.has_permission(business_id, 'fbr.manage') AND (branch_id IS NULL OR app.has_branch_access(business_id, branch_id)));
CREATE POLICY fbr_settings_update ON public.fbr_integration_settings FOR UPDATE TO authenticated
  USING (app.has_permission(business_id, 'fbr.manage') AND (branch_id IS NULL OR app.has_branch_access(business_id, branch_id)))
  WITH CHECK (app.has_permission(business_id, 'fbr.manage') AND (branch_id IS NULL OR app.has_branch_access(business_id, branch_id)));

CREATE POLICY fbr_logs_select ON public.fbr_submission_logs FOR SELECT TO authenticated
  USING (app.has_permission(business_id, 'fbr.view') AND app.has_branch_access(business_id, branch_id));

-- 48-51. Expenses, Notifications & Branch-Scoped Audit Logs
CREATE POLICY exp_cat_select ON public.expense_categories FOR SELECT TO authenticated USING (app.is_business_member(business_id));
CREATE POLICY exp_cat_insert ON public.expense_categories FOR INSERT TO authenticated WITH CHECK (app.has_permission(business_id, 'expenses.manage'));
CREATE POLICY exp_cat_update ON public.expense_categories FOR UPDATE TO authenticated
  USING (app.has_permission(business_id, 'expenses.manage')) WITH CHECK (app.has_permission(business_id, 'expenses.manage'));

CREATE POLICY expenses_select ON public.expenses FOR SELECT TO authenticated
  USING (app.has_permission(business_id, 'expenses.view') AND app.has_branch_access(business_id, branch_id));
CREATE POLICY expenses_update ON public.expenses FOR UPDATE TO authenticated
  USING (app.has_permission(business_id, 'expenses.manage') AND app.has_branch_access(business_id, branch_id))
  WITH CHECK (app.has_permission(business_id, 'expenses.manage') AND app.has_branch_access(business_id, branch_id));

CREATE POLICY notifications_select ON public.notifications FOR SELECT TO authenticated
  USING (
    app.is_business_member(business_id)
    AND (branch_id IS NULL OR app.has_branch_access(business_id, branch_id))
    AND (user_id IS NULL OR user_id = auth.uid())
  );
CREATE POLICY notifications_update ON public.notifications FOR UPDATE TO authenticated
  USING (
    app.is_business_member(business_id)
    AND (branch_id IS NULL OR app.has_branch_access(business_id, branch_id))
    AND (user_id IS NULL OR user_id = auth.uid())
  )
  WITH CHECK (user_id IS NULL OR user_id = auth.uid());

CREATE POLICY audit_logs_select ON public.audit_logs FOR SELECT TO authenticated
  USING (
    app.has_permission(business_id, 'audit.view')
    AND (
      app.is_business_owner(business_id)
      OR (app.has_business_wide_access(business_id) AND branch_id IS NULL)
      OR (branch_id IS NOT NULL AND app.has_branch_access(business_id, branch_id))
    )
  );
