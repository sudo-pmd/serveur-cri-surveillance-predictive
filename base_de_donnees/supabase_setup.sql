-- A coller dans Supabase > SQL Editor > Run (une seule fois, relancable sans risque)

-- 1. Table de commande Site -> MATLAB (absente : erreur 404 PGRST205)
create table if not exists public.commande_serveur_cri (
  id              int primary key,
  data_mode       text    not null default 'rejeu_reel',
  scenario        text    not null default 'normal',
  esp32_live      boolean not null default false,
  sync_now_token  int     not null default 0,
  updated_at      timestamptz not null default now()
);
insert into public.commande_serveur_cri (id) values (1) on conflict (id) do nothing;

alter table public.commande_serveur_cri enable row level security;
drop policy if exists "commande_anon_all" on public.commande_serveur_cri;
create policy "commande_anon_all" on public.commande_serveur_cri
  for all to anon using (true) with check (true);

-- 2. Colonnes manquantes de l'historique (erreur PGRST204 composant_critique)
alter table public.surveillance_serveur_cri
  add column if not exists pc_timestamp        timestamptz,
  add column if not exists t_sim_min           double precision,
  add column if not exists cpu_ghz             double precision,
  add column if not exists puissance_w         double precision,
  add column if not exists temp_c              double precision,
  add column if not exists vent_pct            double precision,
  add column if not exists net_mbps            double precision,
  add column if not exists net_out_mbps        double precision,
  add column if not exists disk_go             double precision,
  add column if not exists ram_swap_mo         double precision,
  add column if not exists ssh_echec_min       double precision,
  add column if not exists son_db              double precision,
  add column if not exists son_temps_s         bigint,
  add column if not exists son_source          text,
  add column if not exists score_mahal         double precision,
  add column if not exists seuil_mahal         double precision,
  add column if not exists score_cyber         double precision,
  add column if not exists rul_thermique_min   double precision,
  add column if not exists rul_bas             double precision,
  add column if not exists rul_haut            double precision,
  add column if not exists rul_stockage_min    double precision,
  add column if not exists rul_memoire_min     double precision,
  add column if not exists rul_globale_min     double precision,
  add column if not exists composant_critique  text,
  add column if not exists pente_temp          double precision,
  add column if not exists indice_sante        int,
  add column if not exists etat_code           int,
  add column if not exists etat_texte          text,
  add column if not exists cause_probable      text,
  add column if not exists scenario            text,
  add column if not exists data_mode           text,
  add column if not exists son_mode            text,
  add column if not exists serveur_connecte    boolean,
  add column if not exists mesure_timestamp    timestamptz,
  add column if not exists temps_relatif_label text,
  add column if not exists disk_ref_go         double precision,
  add column if not exists details_materiel    jsonb;

-- 3. Recharger le cache de schema de l'API (sinon l'erreur persiste quelques minutes)
notify pgrst, 'reload schema';
