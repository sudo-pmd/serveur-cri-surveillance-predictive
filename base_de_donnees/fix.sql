-- 1. Colonnes details_materiel (JSONB) pour exposer toutes les sondes du chassis
--    a la nouvelle page "Le serveur en direct" sans alourdir le schema.
ALTER TABLE public.etat_courant_cri
  ADD COLUMN IF NOT EXISTS details_materiel JSONB;

ALTER TABLE public.surveillance_serveur_cri
  ADD COLUMN IF NOT EXISTS details_materiel JSONB;

-- 2. Colonnes materielles optionnelles sur la table serveur temps reel
ALTER TABLE public.mesures_serveur_live_cri
  ADD COLUMN IF NOT EXISTS temp_cpu1_c           DOUBLE PRECISION,
  ADD COLUMN IF NOT EXISTS temp_cpu2_c           DOUBLE PRECISION,
  ADD COLUMN IF NOT EXISTS temp_memoire_max_c    DOUBLE PRECISION,
  ADD COLUMN IF NOT EXISTS temp_alim_max_c       DOUBLE PRECISION,
  ADD COLUMN IF NOT EXISTS disque_lecture_mo_s   DOUBLE PRECISION,
  ADD COLUMN IF NOT EXISTS disque_ecriture_mo_s  DOUBLE PRECISION,
  ADD COLUMN IF NOT EXISTS disque_latence_max_ms DOUBLE PRECISION,
  ADD COLUMN IF NOT EXISTS ram_utilisee_go       DOUBLE PRECISION,
  ADD COLUMN IF NOT EXISTS ram_active_go         DOUBLE PRECISION,
  ADD COLUMN IF NOT EXISTS ram_ballon_mo         DOUBLE PRECISION,
  ADD COLUMN IF NOT EXISTS reseau_paquets_perdus INTEGER,
  ADD COLUMN IF NOT EXISTS vm_allumees           INTEGER,
  ADD COLUMN IF NOT EXISTS vm_total              INTEGER,
  ADD COLUMN IF NOT EXISTS vcpu_actifs           INTEGER,
  ADD COLUMN IF NOT EXISTS cpu_ready_pct         DOUBLE PRECISION,
  ADD COLUMN IF NOT EXISTS alim1_w               DOUBLE PRECISION,
  ADD COLUMN IF NOT EXISTS alim2_w               DOUBLE PRECISION,
  ADD COLUMN IF NOT EXISTS alim_ok               INTEGER,
  ADD COLUMN IF NOT EXISTS alim_total            INTEGER,
  ADD COLUMN IF NOT EXISTS uptime_h              DOUBLE PRECISION;

-- 3. Mini-table singleton de commande Web -> MATLAB (bouton Direct <-> Rejeu CSV)
CREATE TABLE IF NOT EXISTS public.commande_mode_cri (
  id             INTEGER PRIMARY KEY DEFAULT 1 CHECK (id = 1),
  cmd_seq        BIGINT NOT NULL DEFAULT 0,          -- Compteur incremente a chaque clic Web
  data_mode      TEXT NOT NULL DEFAULT 'direct',     -- 'direct' | 'rejeu_reel'
  son_mode       TEXT NOT NULL DEFAULT 'live',       -- 'live' | 'archive'
  scenario       TEXT NOT NULL DEFAULT 'normal',     -- 'normal' | 6 scenarios de panne/cyber
  sync_now       BOOLEAN NOT NULL DEFAULT false,     -- true = recaler le rejeu sur HH:MM:SS PC
  updated_at     TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

INSERT INTO public.commande_mode_cri (id, cmd_seq, data_mode, son_mode, scenario, sync_now)
VALUES (1, 0, 'direct', 'live', 'normal', false)
ON CONFLICT (id) DO NOTHING;

ALTER TABLE public.commande_mode_cri ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "Lecture publique commande mode" ON public.commande_mode_cri;
CREATE POLICY "Lecture publique commande mode"
  ON public.commande_mode_cri FOR SELECT USING (true);
DROP POLICY IF EXISTS "Insertion publique commande mode" ON public.commande_mode_cri;
CREATE POLICY "Insertion publique commande mode"
  ON public.commande_mode_cri FOR INSERT WITH CHECK (true);
DROP POLICY IF EXISTS "Maj publique commande mode" ON public.commande_mode_cri;
CREATE POLICY "Maj publique commande mode"
  ON public.commande_mode_cri FOR UPDATE USING (true) WITH CHECK (true);

DO $$
BEGIN
  EXECUTE 'ALTER PUBLICATION supabase_realtime ADD TABLE public.commande_mode_cri';
EXCEPTION
  WHEN duplicate_object THEN NULL;
  WHEN undefined_object THEN NULL;
END $$;