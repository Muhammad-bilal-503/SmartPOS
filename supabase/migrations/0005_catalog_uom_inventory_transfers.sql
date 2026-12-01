-- 0005_catalog_uom_inventory_transfers.sql
-- SmartPOS v1: Categories, Products, Variants, Wholesale UOMs, Barcodes, Inventory Balances, Batches & Stock Transfers.

-- 17. categories
CREATE TABLE public.categories (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id UUID NOT NULL REFERENCES public.businesses(id) ON DELETE CASCADE,
  parent_id UUID,
  name TEXT NOT NULL CHECK (char_length(trim(name)) >= 1),
  description TEXT,
  is_active BOOLEAN NOT NULL DEFAULT true,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (business_id, id),
  FOREIGN KEY (business_id, parent_id) REFERENCES public.categories(business_id, id) ON DELETE SET NULL (parent_id)
);

CREATE TRIGGER trg_categories_updated_at
  BEFORE UPDATE ON public.categories
  FOR EACH ROW EXECUTE FUNCTION app.set_updated_at();

-- 18. products
CREATE TABLE public.products (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id UUID NOT NULL REFERENCES public.businesses(id) ON DELETE CASCADE,
  category_id UUID,
  name TEXT NOT NULL CHECK (char_length(trim(name)) >= 1),
  description TEXT,
  brand TEXT,
  base_unit TEXT NOT NULL DEFAULT 'pcs',
  tax_rate NUMERIC(5,2) NOT NULL DEFAULT 0.00 CHECK (tax_rate >= 0 AND tax_rate <= 100),
  has_variants BOOLEAN NOT NULL DEFAULT false,
  track_inventory BOOLEAN NOT NULL DEFAULT true,
  track_batches BOOLEAN NOT NULL DEFAULT false,
  is_active BOOLEAN NOT NULL DEFAULT true,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (business_id, id),
  FOREIGN KEY (business_id, category_id) REFERENCES public.categories(business_id, id) ON DELETE SET NULL (category_id)
);

CREATE TRIGGER trg_products_updated_at
  BEFORE UPDATE ON public.products
  FOR EACH ROW EXECUTE FUNCTION app.set_updated_at();

-- 19. product_variants
CREATE TABLE public.product_variants (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id UUID NOT NULL REFERENCES public.businesses(id) ON DELETE CASCADE,
  product_id UUID NOT NULL,
  sku TEXT NOT NULL,
  name TEXT NOT NULL DEFAULT 'Default',
  attributes JSONB NOT NULL DEFAULT '{}'::jsonb,
  cost_price NUMERIC(14,2) NOT NULL DEFAULT 0.00 CHECK (cost_price >= 0),
  selling_price NUMERIC(14,2) NOT NULL CHECK (selling_price >= 0),
  wholesale_price NUMERIC(14,2) CHECK (wholesale_price IS NULL OR wholesale_price >= 0),
  reorder_level NUMERIC(14,3) NOT NULL DEFAULT 5.000 CHECK (reorder_level >= 0),
  is_active BOOLEAN NOT NULL DEFAULT true,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (business_id, sku),
  UNIQUE (business_id, id),
  FOREIGN KEY (business_id, product_id) REFERENCES public.products(business_id, id) ON DELETE CASCADE
);

CREATE TRIGGER trg_product_variants_updated_at
  BEFORE UPDATE ON public.product_variants
  FOR EACH ROW EXECUTE FUNCTION app.set_updated_at();

-- 20. variant_uoms
CREATE TABLE public.variant_uoms (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id UUID NOT NULL REFERENCES public.businesses(id) ON DELETE CASCADE,
  variant_id UUID NOT NULL,
  unit_name TEXT NOT NULL CHECK (char_length(trim(unit_name)) >= 1),
  conversion_to_base NUMERIC(14,4) NOT NULL CHECK (conversion_to_base > 0),
  selling_price NUMERIC(14,2) CHECK (selling_price IS NULL OR selling_price >= 0),
  wholesale_price NUMERIC(14,2) CHECK (wholesale_price IS NULL OR wholesale_price >= 0),
  barcode TEXT,
  is_base_unit BOOLEAN NOT NULL DEFAULT false,
  is_purchase_unit BOOLEAN NOT NULL DEFAULT true,
  is_sales_unit BOOLEAN NOT NULL DEFAULT true,
  is_active BOOLEAN NOT NULL DEFAULT true,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (business_id, variant_id, unit_name),
  UNIQUE (business_id, id),
  FOREIGN KEY (business_id, variant_id) REFERENCES public.product_variants(business_id, id) ON DELETE CASCADE
);

CREATE TRIGGER trg_variant_uoms_updated_at
  BEFORE UPDATE ON public.variant_uoms
  FOR EACH ROW EXECUTE FUNCTION app.set_updated_at();

-- 21. variant_barcodes
CREATE TABLE public.variant_barcodes (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id UUID NOT NULL REFERENCES public.businesses(id) ON DELETE CASCADE,
  variant_id UUID NOT NULL,
  uom_id UUID,
  barcode TEXT NOT NULL,
  is_primary BOOLEAN NOT NULL DEFAULT false,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (business_id, barcode),
  FOREIGN KEY (business_id, variant_id) REFERENCES public.product_variants(business_id, id) ON DELETE CASCADE,
  FOREIGN KEY (business_id, uom_id) REFERENCES public.variant_uoms(business_id, id) ON DELETE SET NULL (uom_id)
);

-- 22. inventory_balances (base unit single source of truth per warehouse + variant)
CREATE TABLE public.inventory_balances (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id UUID NOT NULL REFERENCES public.businesses(id) ON DELETE CASCADE,
  warehouse_id UUID NOT NULL,
  variant_id UUID NOT NULL,
  quantity_on_hand NUMERIC(14,3) NOT NULL DEFAULT 0.000,
  reserved_quantity NUMERIC(14,3) NOT NULL DEFAULT 0.000 CHECK (reserved_quantity >= 0),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (business_id, warehouse_id, variant_id),
  UNIQUE (business_id, id),
  FOREIGN KEY (business_id, warehouse_id) REFERENCES public.warehouses(business_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (business_id, variant_id) REFERENCES public.product_variants(business_id, id) ON DELETE RESTRICT
);

CREATE TRIGGER trg_inventory_balances_updated_at
  BEFORE UPDATE ON public.inventory_balances
  FOR EACH ROW EXECUTE FUNCTION app.set_updated_at();

-- 23. inventory_batches (purchase_item_id FK attached in 0007 after purchase_items exists)
CREATE TABLE public.inventory_batches (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id UUID NOT NULL REFERENCES public.businesses(id) ON DELETE CASCADE,
  warehouse_id UUID NOT NULL,
  variant_id UUID NOT NULL,
  purchase_item_id UUID,
  batch_number TEXT NOT NULL,
  manufactured_date DATE,
  expiry_date DATE,
  purchase_cost NUMERIC(14,2) NOT NULL DEFAULT 0.00 CHECK (purchase_cost >= 0),
  received_quantity NUMERIC(14,3) NOT NULL CHECK (received_quantity >= 0),
  available_quantity NUMERIC(14,3) NOT NULL CHECK (available_quantity >= 0 AND available_quantity <= received_quantity),
  status TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'depleted', 'expired', 'quarantined')),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (business_id, warehouse_id, variant_id, batch_number),
  UNIQUE (business_id, id),
  FOREIGN KEY (business_id, warehouse_id) REFERENCES public.warehouses(business_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (business_id, variant_id) REFERENCES public.product_variants(business_id, id) ON DELETE RESTRICT
);

CREATE TRIGGER trg_inventory_batches_updated_at
  BEFORE UPDATE ON public.inventory_batches
  FOR EACH ROW EXECUTE FUNCTION app.set_updated_at();

-- 24. stock_transfers
CREATE TABLE public.stock_transfers (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id UUID NOT NULL REFERENCES public.businesses(id) ON DELETE CASCADE,
  transfer_number TEXT NOT NULL,
  source_warehouse_id UUID NOT NULL,
  destination_warehouse_id UUID NOT NULL,
  source_branch_id UUID,
  destination_branch_id UUID,
  status transfer_status NOT NULL DEFAULT 'draft',
  idempotency_key UUID NOT NULL,
  receiving_idempotency_keys UUID[] NOT NULL DEFAULT '{}'::UUID[],
  created_by UUID NOT NULL REFERENCES public.profiles(id),
  dispatched_by UUID REFERENCES public.profiles(id),
  dispatched_at TIMESTAMPTZ,
  received_by UUID REFERENCES public.profiles(id),
  received_at TIMESTAMPTZ,
  canceled_by UUID REFERENCES public.profiles(id),
  canceled_at TIMESTAMPTZ,
  notes TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (source_warehouse_id <> destination_warehouse_id),
  UNIQUE (business_id, transfer_number),
  UNIQUE (business_id, idempotency_key),
  UNIQUE (business_id, id),
  FOREIGN KEY (business_id, source_warehouse_id) REFERENCES public.warehouses(business_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (business_id, destination_warehouse_id) REFERENCES public.warehouses(business_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (business_id, source_branch_id) REFERENCES public.branches(business_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (business_id, destination_branch_id) REFERENCES public.branches(business_id, id) ON DELETE RESTRICT
);

CREATE TRIGGER trg_stock_transfers_updated_at
  BEFORE UPDATE ON public.stock_transfers
  FOR EACH ROW EXECUTE FUNCTION app.set_updated_at();

-- 25. stock_transfer_items
CREATE TABLE public.stock_transfer_items (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id UUID NOT NULL REFERENCES public.businesses(id) ON DELETE CASCADE,
  transfer_id UUID NOT NULL,
  variant_id UUID NOT NULL,
  batch_id UUID,
  requested_base_quantity NUMERIC(14,3) NOT NULL CHECK (requested_base_quantity > 0),
  dispatched_base_quantity NUMERIC(14,3) NOT NULL DEFAULT 0.000 CHECK (dispatched_base_quantity >= 0),
  accepted_base_quantity NUMERIC(14,3) NOT NULL DEFAULT 0.000 CHECK (accepted_base_quantity >= 0),
  damaged_base_quantity NUMERIC(14,3) NOT NULL DEFAULT 0.000 CHECK (damaged_base_quantity >= 0),
  missing_base_quantity NUMERIC(14,3) NOT NULL DEFAULT 0.000 CHECK (missing_base_quantity >= 0),
  unit_cost NUMERIC(14,2) NOT NULL DEFAULT 0.00 CHECK (unit_cost >= 0),
  notes TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (accepted_base_quantity + damaged_base_quantity + missing_base_quantity <= dispatched_base_quantity),
  UNIQUE (business_id, id),
  FOREIGN KEY (business_id, transfer_id) REFERENCES public.stock_transfers(business_id, id) ON DELETE CASCADE,
  FOREIGN KEY (business_id, variant_id) REFERENCES public.product_variants(business_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (business_id, batch_id) REFERENCES public.inventory_batches(business_id, id) ON DELETE RESTRICT
);

CREATE TRIGGER trg_stock_transfer_items_updated_at
  BEFORE UPDATE ON public.stock_transfer_items
  FOR EACH ROW EXECUTE FUNCTION app.set_updated_at();
