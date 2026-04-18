-- ═══════════════════════════════════════════════════════════
--  AURUM — Partner Finance Tracker
--  Supabase SQL Schema
--  Run this in: Supabase Dashboard → SQL Editor → New Query
-- ═══════════════════════════════════════════════════════════


-- ── EXTENSIONS ─────────────────────────────────────────────
CREATE EXTENSION IF NOT EXISTS "uuid-ossp";


-- ── 1. PROFILES ─────────────────────────────────────────────
-- Extends Supabase auth.users with a display name
CREATE TABLE IF NOT EXISTS public.profiles (
  id            UUID PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
  email         TEXT,
  display_name  TEXT,
  created_at    TIMESTAMPTZ DEFAULT NOW()
);

-- Auto-create profile on user sign-up
CREATE OR REPLACE FUNCTION public.handle_new_user()
RETURNS TRIGGER AS $$
BEGIN
  INSERT INTO public.profiles (id, email, display_name)
  VALUES (
    NEW.id,
    NEW.email,
    COALESCE(NEW.raw_user_meta_data->>'display_name', split_part(NEW.email, '@', 1))
  )
  ON CONFLICT (id) DO NOTHING;
  RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

DROP TRIGGER IF EXISTS on_auth_user_created ON auth.users;
CREATE TRIGGER on_auth_user_created
  AFTER INSERT ON auth.users
  FOR EACH ROW EXECUTE FUNCTION public.handle_new_user();


-- ── 2. TRANSACTIONS ─────────────────────────────────────────
CREATE TABLE IF NOT EXISTS public.transactions (
  id          UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  user_id     UUID NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  amount      NUMERIC(12, 2) NOT NULL CHECK (amount > 0),
  category    TEXT NOT NULL CHECK (category IN ('Stock', 'Shipping', 'Ads', 'Misc', 'Settlement')),
  note        TEXT,
  date        DATE NOT NULL DEFAULT CURRENT_DATE,
  created_by  UUID REFERENCES public.profiles(id),
  created_at  TIMESTAMPTZ DEFAULT NOW()
);

-- Index for fast per-user and date queries
CREATE INDEX IF NOT EXISTS idx_transactions_user_id   ON public.transactions(user_id);
CREATE INDEX IF NOT EXISTS idx_transactions_category  ON public.transactions(category);
CREATE INDEX IF NOT EXISTS idx_transactions_date      ON public.transactions(date);


-- ── 3. SETTLEMENTS ──────────────────────────────────────────
CREATE TABLE IF NOT EXISTS public.settlements (
  id          UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  settled_by  UUID NOT NULL REFERENCES public.profiles(id),
  amount      NUMERIC(12, 2) NOT NULL DEFAULT 0,
  note        TEXT,
  settled_at  TIMESTAMPTZ DEFAULT NOW(),
  created_at  TIMESTAMPTZ DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_settlements_date ON public.settlements(settled_at);


-- ── 4. GOALS ────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS public.goals (
  id             UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  name           TEXT NOT NULL,
  target_amount  NUMERIC(12, 2) NOT NULL CHECK (target_amount > 0),
  category       TEXT CHECK (category IN ('Stock', 'Shipping', 'Ads', 'Misc') OR category IS NULL),
  created_by     UUID REFERENCES public.profiles(id),
  created_at     TIMESTAMPTZ DEFAULT NOW()
);


-- ═══════════════════════════════════════════════════════════
--  ROW LEVEL SECURITY (RLS)
--  All authenticated users can see all data (partner model).
--  Adjust if you want per-user isolation.
-- ═══════════════════════════════════════════════════════════

ALTER TABLE public.profiles     ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.transactions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.settlements  ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.goals        ENABLE ROW LEVEL SECURITY;

-- Profiles: authenticated users can read all, update only their own
CREATE POLICY "profiles_select_authenticated"
  ON public.profiles FOR SELECT
  TO authenticated USING (true);

CREATE POLICY "profiles_insert_own"
  ON public.profiles FOR INSERT
  TO authenticated WITH CHECK (id = auth.uid());

CREATE POLICY "profiles_update_own"
  ON public.profiles FOR UPDATE
  TO authenticated USING (id = auth.uid());

-- Transactions: all authenticated partners can read & write
CREATE POLICY "transactions_select_authenticated"
  ON public.transactions FOR SELECT
  TO authenticated USING (true);

CREATE POLICY "transactions_insert_authenticated"
  ON public.transactions FOR INSERT
  TO authenticated WITH CHECK (true);

CREATE POLICY "transactions_delete_authenticated"
  ON public.transactions FOR DELETE
  TO authenticated USING (true);

-- Settlements: all authenticated partners can read & write
CREATE POLICY "settlements_select_authenticated"
  ON public.settlements FOR SELECT
  TO authenticated USING (true);

CREATE POLICY "settlements_insert_authenticated"
  ON public.settlements FOR INSERT
  TO authenticated WITH CHECK (true);

-- Goals: all authenticated partners can read & write
CREATE POLICY "goals_select_authenticated"
  ON public.goals FOR SELECT
  TO authenticated USING (true);

CREATE POLICY "goals_insert_authenticated"
  ON public.goals FOR INSERT
  TO authenticated WITH CHECK (true);

CREATE POLICY "goals_delete_authenticated"
  ON public.goals FOR DELETE
  TO authenticated USING (true);


-- ═══════════════════════════════════════════════════════════
--  USEFUL VIEWS
-- ═══════════════════════════════════════════════════════════

-- Balance summary per user (excluding settlements)
CREATE OR REPLACE VIEW public.user_balances AS
SELECT
  p.id AS user_id,
  p.display_name,
  p.email,
  COALESCE(SUM(t.amount), 0) AS total_paid,
  COUNT(t.id)                AS transaction_count
FROM public.profiles p
LEFT JOIN public.transactions t
  ON t.user_id = p.id
  AND t.category != 'Settlement'
GROUP BY p.id, p.display_name, p.email;

-- Spending by category
CREATE OR REPLACE VIEW public.category_totals AS
SELECT
  category,
  COUNT(*)        AS count,
  SUM(amount)     AS total,
  AVG(amount)     AS average,
  MAX(amount)     AS largest
FROM public.transactions
WHERE category != 'Settlement'
GROUP BY category;

-- Monthly spending summary
CREATE OR REPLACE VIEW public.monthly_summary AS
SELECT
  TO_CHAR(date, 'YYYY-MM') AS month,
  COUNT(*)                  AS transactions,
  SUM(amount)               AS total,
  MAX(amount)               AS largest_transaction
FROM public.transactions
WHERE category != 'Settlement'
GROUP BY TO_CHAR(date, 'YYYY-MM')
ORDER BY month DESC;


-- ═══════════════════════════════════════════════════════════
--  SAMPLE DATA (Optional — delete before production)
-- ═══════════════════════════════════════════════════════════

-- Uncomment to seed demo data after signing up two users.
-- Replace the UUIDs with your actual user IDs from auth.users.

/*
-- Get your user IDs:
-- SELECT id, email FROM auth.users;

DO $$
DECLARE
  user1 UUID := 'YOUR-USER-1-UUID-HERE';
  user2 UUID := 'YOUR-USER-2-UUID-HERE';
BEGIN

INSERT INTO public.transactions (user_id, amount, category, date, note) VALUES
  (user1, 1200.00, 'Stock',    CURRENT_DATE - 30, 'Initial inventory purchase'),
  (user2,  350.00, 'Shipping', CURRENT_DATE - 28, 'FedEx monthly contract'),
  (user1,  800.00, 'Ads',      CURRENT_DATE - 25, 'Facebook ads - Q1'),
  (user2, 2100.00, 'Stock',    CURRENT_DATE - 20, 'Restock — top sellers'),
  (user1,  150.00, 'Misc',     CURRENT_DATE - 18, 'Office supplies'),
  (user2,  640.00, 'Ads',      CURRENT_DATE - 14, 'Google Ads campaign'),
  (user1,  920.00, 'Stock',    CURRENT_DATE -  9, 'New product line'),
  (user2,  210.00, 'Shipping', CURRENT_DATE -  5, 'Express shipping batch'),
  (user1,  480.00, 'Ads',      CURRENT_DATE -  2, 'Instagram promotion'),
  (user2,  300.00, 'Misc',     CURRENT_DATE -  1, 'Tools & equipment');

INSERT INTO public.goals (name, target_amount, category, created_by) VALUES
  ('Monthly Ad Budget',  2000.00, 'Ads',      user1),
  ('Stock Reserve Fund', 5000.00, 'Stock',    user1),
  ('Total Revenue Goal', 15000.00, NULL,      user2);

END $$;
*/


-- ═══════════════════════════════════════════════════════════
--  QUICK REFERENCE — Table Columns
-- ═══════════════════════════════════════════════════════════
--
--  profiles        → id, email, display_name, created_at
--  transactions    → id, user_id, amount, category, note, date, created_by, created_at
--  settlements     → id, settled_by, amount, note, settled_at, created_at
--  goals           → id, name, target_amount, category, created_by, created_at
--
--  Views:
--    user_balances     → per-user contribution totals
--    category_totals   → spending breakdown by category
--    monthly_summary   → month-by-month spending timeline
-- ═══════════════════════════════════════════════════════════
