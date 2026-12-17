function res = analyser_serveur_cri(fichier_csv, scenario, utiliser_supabase, fichier_son_csv, idx_debut_force)
% ANALYSER_SERVEUR_CRI
% Traitement des signaux du serveur du CRI (7 canaux : 5 serveur + 1 micro ESP32 + 1 logs SSH).
% - Detecte automatiquement le CSV serveur le plus complet present dans le dossier courant.
% - Aligne sur une grille reguliere de 20 s sans extrapolation divergente.
% - Charge et deduplique le son ESP32 depuis CSV local ou Supabase sur (date, heure).
% - Calibre Mahalanobis sur la reference saine AVANT toute injection de scenario.
% - Extrait les 24 capteurs detailles (capteurs_chassis) et disk_ref_go pour Supabase / Next.js.

    if nargin < 1 || isempty(fichier_csv)
        fichier_csv = choisir_fichier_csv_defaut();
    end
    if nargin < 2 || isempty(scenario)
        scenario = 'normal';
    end
    if nargin < 3 || isempty(utiliser_supabase)
        utiliser_supabase = false;
    end
    if nargin < 4
        if isfile('mesures_son_cri_rows.csv')
            fichier_son_csv = 'mesures_son_cri_rows.csv';
        else
            fichier_son_csv = '';
        end
    end
    if nargin < 5
        idx_debut_force = [];
    end

    if ~isfile(fichier_csv)
        error('analyser_serveur_cri:FichierIntrouvable', ...
              'Fichier CSV serveur introuvable : %s', fichier_csv);
    end

    % 1. Lecture robuste du CSV serveur (separateur ';', virgule decimale, BOM UTF-8)
    opts = detectImportOptions(fichier_csv, 'Delimiter', ';', 'DecimalSeparator', ',');
    opts.VariableNamingRule = 'preserve';
    for col_txt = {'date', 'heure'}
        if any(strcmp(opts.VariableNames, col_txt{1}))
            opts = setvartype(opts, col_txt{1}, 'string');
        end
    end
    T = readtable(fichier_csv, opts);
    T.Properties.VariableNames = erase(T.Properties.VariableNames, char(65279)); % Retire BOM UTF-8
    T.Properties.VariableNames = strtrim(T.Properties.VariableNames);

    t_brut = lire_col_num(T, 'temps_s');
    valide_t = isfinite(t_brut);
    T = T(valide_t, :);
    t_brut = t_brut(valide_t);
    [t_brut, ordre] = sort(t_brut);
    T = T(ordre, :);

    % Chaque releve couvre 20 s : P(W) = Energie_Wh * 3600 / 20
    energie_brut = lire_col_num(T, 'Energie_Wh');
    P_brut = energie_brut * 180.0;

    % 2. Alignement sur une grille reguliere de 20 secondes (extrapolation constante aux bornes)
    dt = 20;
    t0 = floor(min(t_brut) / dt) * dt;
    t_end = ceil(max(t_brut) / dt) * dt;
    t = (t0 : dt : t_end)';
    N = numel(t);

    cpu      = interpoler_signal(t_brut, lire_col_num(T, 'CPU_utilise_GHz'), t);
    puiss    = interpoler_signal(t_brut, P_brut, t);
    temp     = interpoler_signal(t_brut, lire_col_num(T, 'Temp_stockage_max_C'), t);
    vent     = interpoler_signal(t_brut, lire_col_num(T, 'Ventilateur_max_pct'), t);
    net_in   = interpoler_signal(t_brut, lire_col_num(T, 'Reseau_entrant_Mbit_s'), t);
    net_out  = interpoler_signal(t_brut, lire_col_num(T, 'Reseau_sortant_Mbit_s'), t);
    disk_go  = interpoler_signal(t_brut, lire_col_num(T, 'Datastore_libre_Go'), t);
    ram_swap = interpoler_signal(t_brut, lire_col_num(T, 'RAM_swap_Mo'), t);

    % Horodatage reel de chaque pas de la grille
    dt_brut = parser_date_heure_table(T);
    if all(~isnat(dt_brut)) && ~isempty(dt_brut)
        t0_dt = dt_brut(1) - seconds(t_brut(1) - t0);
    elseif any(~isnat(dt_brut))
        idx_ok = find(~isnat(dt_brut), 1, 'first');
        t0_dt = dt_brut(idx_ok) - seconds(t_brut(idx_ok) - t0);
    else
        t0_dt = datetime('now', 'TimeZone', 'UTC') - seconds(t_end - t0);
    end
    horodatage = t0_dt + seconds(t - t0);

    % Extraction des 24 capteurs detailles du chassis (colonnes 100% NaN conservees en NaN)
    champs_chassis = { ...
        'temp_cpu1_c',             'Temp_CPU1_C'; ...
        'temp_cpu2_c',             'Temp_CPU2_C'; ...
        'temp_memoire_max_c',      'Temp_memoire_max_C'; ...
        'temp_alim_max_c',         'Temp_alim_max_C'; ...
        'temp_max_c',              'Temp_max_C'; ...
        'disque_lecture_mo_s',     'Disque_lecture_Mo_s'; ...
        'disque_ecriture_mo_s',    'Disque_ecriture_Mo_s'; ...
        'disque_latence_max_ms',   'Disque_latence_max_ms'; ...
        'datastore_libre_min_pct', 'Datastore_libre_min_pct'; ...
        'ram_pct',                 'RAM_pct'; ...
        'ram_utilisee_go',         'RAM_utilisee_Go'; ...
        'ram_active_go',           'RAM_active_Go'; ...
        'ram_ballon_mo',           'RAM_ballon_Mo'; ...
        'reseau_paquets_perdus',   'Reseau_paquets_perdus'; ...
        'vm_allumees',             'VM_allumees'; ...
        'vm_total',                'VM_total'; ...
        'vcpu_actifs',             'vCPU_actifs'; ...
        'cpu_ready_pct',           'CPU_ready_pct'; ...
        'alim1_w',                 'Alim1_W'; ...
        'alim2_w',                 'Alim2_W'; ...
        'alim_ok',                 'Alim_OK'; ...
        'alim_total',              'Alim_total'; ...
        'uptime_h',                'Uptime_h'; ...
        'alarmes',                 'Alarmes'};

    chassis = struct();
    for c_i = 1:size(champs_chassis, 1)
        col_csv = champs_chassis{c_i, 2};
        col_out = champs_chassis{c_i, 1};
        chassis.(col_out) = interpoler_signal(t_brut, lire_col_num(T, col_csv), t);
    end

    % Calcul dynamique de la capacite de reference du datastore (disk_ref_go)
    pct_libre = chassis.datastore_libre_min_pct;
    ratios_ok = isfinite(disk_go) & isfinite(pct_libre) & (pct_libre > 0.5) & (disk_go > 0);
    if any(ratios_ok)
        disk_ref_go = round(median(disk_go(ratios_ok) ./ (pct_libre(ratios_ok) / 100.0)), 1);
    else
        disk_ref_go = 5193.0; % Repli identique a constants.ts
    end

    % Bornage physique minimal sur les grandeurs strictement positives
    puiss   = max_nan(puiss, 0);
    cpu     = max_nan(cpu, 0);
    vent    = min_nan(max_nan(vent, 0), 100);
    net_in  = max_nan(net_in, 0);
    net_out = max_nan(net_out, 0);
    disk_go = max_nan(disk_go, 0);
    ram_swap = max_nan(ram_swap, 0);

    % 3. Recuperation du 6e canal (bruit ESP32) et du 7e canal (logs SSH)
    [son_moy, son_max, source_son] = recuperer_son_esp32(horodatage, vent, cpu, utiliser_supabase, fichier_son_csv);
    ssh_echec = charger_logs_securite(t, N);

    % Sauvegarde des signaux sains AVANT toute injection de scenario
    noms_canaux = {'CPU (GHz)', 'Puissance (W)', 'Temp. Stockage (C)', ...
                   'Ventilateur (%)', 'Reseau Entrant (Mbit/s)', 'Bruit ESP32 (dB)', 'Echecs SSH (/min)'};
    X_sain = [cpu, puiss, temp, vent, net_in, son_moy, ssh_echec];
    C = size(X_sain, 2);

    % 4. Fenetre de reference saine (24 h si duree >= 28 h, sinon 1800 s ou 60 % initiaux)
    duree_s = max(t) - min(t);
    if duree_s >= 28 * 3600
        ref = (t - t(1)) <= 24 * 3600;
    else
        ref = (t - t(1)) <= 1800;
    end
    if sum(ref) < 20
        ref = false(N, 1);
        ref(1:min(max(20, round(0.6 * N)), N)) = true;
    end

    % Calibration de la reference saine AVANT injection (zero fuite de panne dans le modele)
    mu_ref  = mean(X_sain(ref, :), 1, 'omitnan');
    mu_ref(~isfinite(mu_ref)) = 0;

    % Planchers d'ecart-type realistes pour eviter l'explosion Z-score sur signaux quasi constants
    sig_plancher = [0.05, 1.0, 0.25, 0.5, 0.2, 0.3, 0.5];
    sig_calc = std(X_sain(ref, :), 0, 1, 'omitnan');
    sig_calc(~isfinite(sig_calc)) = 0;
    sig_ref = max(sig_calc, sig_plancher);

    Z_sain = (X_sain - mu_ref) ./ sig_ref;
    Z_sain(~isfinite(Z_sain)) = 0;

    cov_ref = cov(Z_sain(ref, :)) + 1e-3 * eye(C);
    cov_ref = 0.5 * (cov_ref + cov_ref');
    if rcond(cov_ref) < 1e-10
        inv_cov = pinv(cov_ref);
    else
        inv_cov = inv(cov_ref);
    end
    inv_cov = 0.5 * (inv_cov + inv_cov');

    score_mahal_sain = sqrt(max(0, sum((Z_sain * inv_cov) .* Z_sain, 2)));
    seuil_mahal = calculer_quantile(score_mahal_sain(ref), 0.99) * 1.25;
    if ~isfinite(seuil_mahal) || seuil_mahal <= 0
        seuil_mahal = 4.5;
    end

    % 5. Position d'injection du scenario (apres la reference saine)
    if ~isempty(idx_debut_force)
        idx_debut = max(1, min(N, round(idx_debut_force)));
    else
        idx_apres_ref = find(~ref, 1, 'first');
        if ~isempty(idx_apres_ref)
            idx_debut = idx_apres_ref;
        else
            idx_debut = min(N, max(30, round(0.65 * N)));
        end
    end

    % Les pannes s'installent progressivement : l'amplitude monte en douceur (courbe en S)
    % pour que le dashboard passe par Vigilance AVANT l'alerte critique.
    switch lower(char(scenario))
        case 'normal'
            % Aucune injection

        case 'panne_thermique'
            dt_min = (t(idx_debut:N) - t(idx_debut)) / 60.0;
            s_m = montee_progressive(dt_min, 5);
            temp(idx_debut:N)    = temp(idx_debut:N) + 0.75 * dt_min .* s_m;
            vent_new             = vent(idx_debut:N) - 0.25 * dt_min .* s_m;
            vent(idx_debut:N)    = min(vent(idx_debut:N), max(15.0, vent_new));
            son_moy(idx_debut:N) = son_moy(idx_debut:N) + 0.45 * dt_min .* s_m;
            son_max(idx_debut:N) = son_max(idx_debut:N) + 0.55 * dt_min .* s_m;

        case 'usure_ventilateur'
            dt_min = (t(idx_debut:N) - t(idx_debut)) / 60.0;
            s_m = montee_progressive(dt_min, 5);
            son_moy(idx_debut:N) = son_moy(idx_debut:N) + 0.65 * dt_min .* s_m;
            son_max(idx_debut:N) = son_max(idx_debut:N) + 0.80 * dt_min .* s_m;
            temp(idx_debut:N)    = temp(idx_debut:N) + 0.20 * dt_min .* s_m;

        case 'saturation_stockage'
            dt_min = (t(idx_debut:N) - t(idx_debut)) / 60.0;
            s_m = montee_progressive(dt_min, 5);
            disk_go(idx_debut:N) = max(5.0, disk_go(idx_debut:N) - 14.5 * dt_min .* s_m);

        case 'cyber_minage'
            dt_min = (t(idx_debut:N) - t(idx_debut)) / 60.0;
            s_m = montee_progressive(dt_min, 8);
            cpu(idx_debut:N)   = cpu(idx_debut:N) + 3.8 * s_m;
            puiss(idx_debut:N) = puiss(idx_debut:N) + 28.0 * s_m;
            temp(idx_debut:N)  = temp(idx_debut:N) + 0.18 * dt_min .* s_m;

        case 'cyber_ddos'
            idx_vec = (idx_debut:N)';
            s_m = montee_progressive((t(idx_vec) - t(idx_debut)) / 60.0, 6);
            net_in(idx_vec) = net_in(idx_vec) + (35.0 + 5.0 * sin(idx_vec)) .* s_m;
            cpu(idx_vec)    = cpu(idx_vec) + 1.4 * s_m;

        case 'cyber_bruteforce'
            idx_vec = (idx_debut:N)';
            s_m = montee_progressive((t(idx_vec) - t(idx_debut)) / 60.0, 6);
            ssh_echec(idx_vec) = ssh_echec(idx_vec) + (24.0 + 4.0 * sin(idx_vec)) .* s_m;
            cpu(idx_vec)       = cpu(idx_vec) + 0.6 * s_m;
    end

    % 6. Normalisation et scores (Mahalanobis 7 canaux + Cyber)
    X = [cpu, puiss, temp, vent, net_in, son_moy, ssh_echec];
    Z = (X - mu_ref) ./ sig_ref;
    Z(~isfinite(Z)) = 0;

    score_mahal = sqrt(max(0, sum((Z * inv_cov) .* Z, 2)));

    z_cpu = Z(:, 1);
    z_net = Z(:, 5);
    z_ssh = Z(:, 7);
    score_cyber = max(0, z_cpu - 0.6 * max(0, z_net)) ...
                + 0.7 * max(0, z_net - 3.0) ...
                + 0.8 * max(0, z_ssh - 2.5);
    seuil_cyber = 3.5;

    % 7. Lissage EWMA et calcul de RUL multi-composants (Thermique, Stockage, Memoire)
    TEMP_CRITIQUE = 65.0;
    DISK_SEUIL_GO = max(50.0, 0.01 * disk_ref_go); % ~1 % du datastore (min 50 Go)
    SWAP_CRITIQUE = 2048.0;                        % Seuil critique swap memoire (Mo)

    temp_lisse = filtrer_ewma(temp, 0.25);
    son_lisse  = filtrer_ewma(son_moy, 0.25);
    disk_lisse = filtrer_ewma(disk_go, 0.25);
    swap_lisse = filtrer_ewma(ram_swap, 0.25);

    rul_thermique = nan(N, 1);
    rul_bas       = nan(N, 1);
    rul_haut      = nan(N, 1);
    rul_stockage  = nan(N, 1);
    rul_memoire   = nan(N, 1);
    rul_globale   = nan(N, 1);
    comp_critique = repmat("Aucun (Nominal)", N, 1);
    pente_C_min   = zeros(N, 1);

    fenetre_rul = 30; % 10 minutes glissantes (30 * 20 s)
    for i = fenetre_rul:N
        idx_w  = (i - fenetre_rul + 1) : i;
        % Temps centre sur l'instant courant : meme pente, mais polyfit reste bien conditionne
        tw_min = (t(idx_w) - t(i)) / 60.0;

        % A. RUL Thermique
        yw = temp_lisse(idx_w);
        ok_y = isfinite(yw) & isfinite(tw_min);
        if sum(ok_y) >= 10 && isfinite(temp_lisse(i))
            p = polyfit(tw_min(ok_y), yw(ok_y), 1);
            a = p(1);
            pente_C_min(i) = a;
            sigma_res = max(std(yw(ok_y) - polyval(p, tw_min(ok_y))), 0.15);

            if isfinite(temp(i)) && temp(i) >= TEMP_CRITIQUE
                rul_thermique(i) = 0; rul_bas(i) = 0; rul_haut(i) = 0;
            elseif a > 0.08
                marge = max(0, TEMP_CRITIQUE - temp_lisse(i));
                a_haut = a + 0.12 * sigma_res;
                a_bas  = max(0.03, a - 0.12 * sigma_res);
                rul_thermique(i) = min(1440, max(0, marge / a));
                rul_bas(i)       = min(1440, max(0, marge / a_haut));
                rul_haut(i)      = min(1440, max(0, marge / a_bas));
            end
        end

        % B. RUL Stockage
        dw = disk_lisse(idx_w);
        ok_d = isfinite(dw) & isfinite(tw_min);
        if sum(ok_d) >= 10 && isfinite(disk_lisse(i))
            pd = polyfit(tw_min(ok_d), dw(ok_d), 1);
            ad = pd(1);
            if isfinite(disk_go(i)) && disk_go(i) <= DISK_SEUIL_GO
                rul_stockage(i) = 0;
            elseif ad < -0.5
                rul_stockage(i) = min(1440, max(0, (disk_lisse(i) - DISK_SEUIL_GO) / abs(ad)));
            end
        end

        % C. RUL Memoire / Swap
        sw = swap_lisse(idx_w);
        ok_s = isfinite(sw) & isfinite(tw_min);
        if sum(ok_s) >= 10 && isfinite(swap_lisse(i))
            ps = polyfit(tw_min(ok_s), sw(ok_s), 1);
            as = ps(1);
            if isfinite(ram_swap(i)) && ram_swap(i) >= SWAP_CRITIQUE
                rul_memoire(i) = 0;
            elseif as > 5.0
                rul_memoire(i) = min(1440, max(0, (SWAP_CRITIQUE - swap_lisse(i)) / as));
            end
        end

        % Synthese RUL globale (minimum des composants actifs)
        candidats = [rul_thermique(i), rul_stockage(i), rul_memoire(i)];
        noms_comp = ["Thermique (Stockage)", "Espace Disque (Datastore)", "Memoire (Swap)"];
        if any(isfinite(candidats))
            [val_min, idx_min] = min(candidats, [], 'omitnan');
            rul_globale(i) = val_min;
            comp_critique(i) = noms_comp(idx_min);
        end
    end

    % 8. Confirmation sur 3 fenetres consecutives et diagnostic
    brut_alerte = (score_mahal > seuil_mahal) | (score_cyber > seuil_cyber) | ...
                  (~isnan(rul_globale) & rul_globale < 30);
    % Pre-alerte : une RUL sous 90 min declenche la Vigilance bien avant la panne.
    % Alerte critique : alerte confirmee 3 fois ET severe (score > 1,5 x seuil ou RUL < 30 min).
    pre_alerte = ~isnan(rul_globale) & rul_globale < 90;
    severe = (score_mahal > 1.5 * seuil_mahal) | (score_cyber > 1.5 * seuil_cyber) | ...
             (~isnan(rul_globale) & rul_globale < 30);
    etat_alerte  = zeros(N, 1);
    indice_sante = zeros(N, 1);
    causes       = strings(N, 1);

    for i = 1:N
        if brut_alerte(i)
            if i >= 3 && brut_alerte(i-1) && brut_alerte(i-2) && severe(i)
                etat_alerte(i) = 2;
            else
                etat_alerte(i) = 1;
            end
        elseif pre_alerte(i)
            etat_alerte(i) = 1;
        end
        indice_sante(i) = max(0, min(100, round(100 * exp(-max(0, score_mahal(i) - 2.0) / 15.0))));
        causes(i) = diagnostiquer_cause(Z(i, :), pente_C_min(i), rul_thermique(i), ...
                                        rul_stockage(i), rul_memoire(i), etat_alerte(i));
    end

    % 9. Assemblage de la structure de sortie
    res.fichier_csv   = fichier_csv;
    res.t             = t;
    res.horodatage    = horodatage;
    res.ref           = ref;
    res.idx_debut     = idx_debut;
    res.X_sain        = X_sain;
    res.X             = X;
    res.Z             = Z;
    res.mu_ref        = mu_ref;
    res.sig_ref       = sig_ref;
    res.inv_cov       = inv_cov;
    res.noms_canaux   = noms_canaux;
    res.cpu           = cpu;
    res.puiss         = puiss;
    res.temp          = temp;
    res.temp_lisse    = temp_lisse;
    res.vent          = vent;
    res.net_in        = net_in;
    res.net_out       = net_out;
    res.disk_go       = disk_go;
    res.disk_ref_go   = disk_ref_go;
    res.DISK_SEUIL_GO = DISK_SEUIL_GO;
    res.ram_swap      = ram_swap;
    res.SWAP_CRITIQUE = SWAP_CRITIQUE;
    res.ssh_echec     = ssh_echec;
    res.son_moy       = son_moy;
    res.son_max       = son_max;
    res.son_lisse     = son_lisse;
    res.source_son    = source_son;
    res.chassis       = chassis;
    res.score_mahal   = score_mahal;
    res.seuil_mahal   = seuil_mahal;
    res.score_cyber   = score_cyber;
    res.seuil_cyber   = seuil_cyber;
    res.rul_thermique = rul_thermique;
    res.rul_bas       = rul_bas;
    res.rul_haut      = rul_haut;
    res.rul_stockage  = rul_stockage;
    res.rul_memoire   = rul_memoire;
    res.rul_globale   = rul_globale;
    res.comp_critique = comp_critique;
    res.pente_C_min   = pente_C_min;
    res.TEMP_CRITIQUE = TEMP_CRITIQUE;
    res.etat_alerte   = etat_alerte;
    res.indice_sante  = indice_sante;
    res.causes        = causes;
    res.scenario      = char(scenario);
end

%% Fonctions utilitaires locales

function s = montee_progressive(dt_min, duree_min)
% Facteur 0 -> 1 en S (smoothstep) sur duree_min minutes : la panne demarre doucement.
    x = min(1, max(0, dt_min ./ duree_min));
    s = x .* x .* (3 - 2 * x);
end

function f = choisir_fichier_csv_defaut()
    candidats = { ...
        'mesures-avancees-serveur-20261216-2226.csv', ...
        'mesures-avancees-serveur-20261214-1400.csv', ...
        'mesures-avancees-serveur-20261210-2233.csv'};
    for i = 1:numel(candidats)
        if isfile(candidats{i})
            f = candidats{i};
            return;
        end
    end
    f = candidats{1};
end

function v = lire_col_num(T, nom_col)
    N = height(T);
    if ~any(strcmp(T.Properties.VariableNames, nom_col))
        v = nan(N, 1);
        return;
    end
    raw = T.(nom_col);
    if isnumeric(raw)
        v = double(raw(:));
    elseif islogical(raw)
        v = double(raw(:));
    elseif iscell(raw)
        s = strrep(strtrim(string(raw(:))), ',', '.');
        v = str2double(s);
    elseif isstring(raw) || iscategorical(raw)
        s = strrep(strtrim(string(raw(:))), ',', '.');
        v = str2double(s);
    else
        v = nan(N, 1);
    end
end

function dt_out = parser_date_heure_table(T)
    N = height(T);
    dt_out = NaT(N, 1);
    if ~any(strcmp(T.Properties.VariableNames, 'date')) || ~any(strcmp(T.Properties.VariableNames, 'heure'))
        return;
    end
    d_col = T.date;
    h_col = T.heure;
    if isdatetime(d_col) && isduration(h_col)
        dt_out = dateshift(d_col, 'start', 'day') + h_col;
    else
        s = strtrim(string(d_col)) + " " + strtrim(string(h_col));
        try
            dt_out = datetime(s, 'InputFormat', 'yyyy-MM-dd HH:mm:ss');
        catch
            try
                dt_out = datetime(s);
            catch
                dt_out = NaT(N, 1);
            end
        end
    end
end

function y_clean = interpoler_signal(t_brut, y_brut, t_cible)
    valide = isfinite(y_brut) & isfinite(t_brut);
    if ~any(valide)
        y_clean = nan(size(t_cible));
        return;
    end
    [tu, idx] = unique(t_brut(valide));
    yu = y_brut(valide);
    yu = yu(idx);
    if numel(tu) == 1
        y_clean = repmat(yu(1), size(t_cible));
        return;
    end
    y_clean = interp1(tu, yu, t_cible, 'linear', NaN);
    y_clean(t_cible < tu(1))   = yu(1);
    y_clean(t_cible > tu(end)) = yu(end);
end

function y_lisse = filtrer_ewma(y, alpha)
    y_lisse = nan(size(y));
    idx_init = find(isfinite(y), 1, 'first');
    if isempty(idx_init), return; end
    y_lisse(idx_init) = y(idx_init);
    for k = (idx_init + 1):numel(y)
        if isfinite(y(k))
            y_lisse(k) = alpha * y(k) + (1 - alpha) * y_lisse(k - 1);
        else
            y_lisse(k) = y_lisse(k - 1);
        end
    end
end

function q = calculer_quantile(v, p)
    v = sort(v(isfinite(v)));
    n = numel(v);
    if n == 0, q = 1; return; end
    if n == 1, q = v(1); return; end
    pos = 1 + p * (n - 1);
    i_bas = floor(pos);
    i_haut = ceil(pos);
    if i_bas == i_haut
        q = v(i_bas);
    else
        q = v(i_bas) + (pos - i_bas) * (v(i_haut) - v(i_bas));
    end
end

function out = max_nan(x, borne)
    out = x;
    m = isfinite(x) & (x < borne);
    out(m) = borne;
end

function out = min_nan(x, borne)
    out = x;
    m = isfinite(x) & (x > borne);
    out(m) = borne;
end

function ssh_vec = charger_logs_securite(t, N)
    if isfile('logs_systeme.csv')
        try
            Tl = readtable('logs_systeme.csv');
            ssh_vec = interpoler_signal(lire_col_num(Tl, 'temps_s'), ...
                                        lire_col_num(Tl, 'ssh_echec_min'), t);
            ssh_vec = max_nan(ssh_vec, 0);
            if any(isfinite(ssh_vec)), return; end
        catch
        end
    end
    stream = RandStream('mt19937ar', 'Seed', 12);
    ssh_vec = max(0, round(0.3 + 0.5 * randn(stream, N, 1)));
end

function cause = diagnostiquer_cause(z_vec, pente_temp, rul_th, rul_dk, rul_rm, etat)
    if etat == 0
        cause = "Fonctionnement nominal - parametres physiques, acoustiques et reseau coherents";
        return;
    end
    z_vec(~isfinite(z_vec)) = 0;
    if z_vec(7) > 3.5
        cause = "Rafale d'echecs d'authentification SSH (attaque par force brute detectee)";
    elseif z_vec(5) > 4.0
        cause = "Saturation trafic reseau entrant (suspicion attaque DDoS)";
    elseif z_vec(1) > 3.5 && z_vec(2) > 3.0 && z_vec(5) < 1.5
        cause = "Charge CPU et puissance elevees sans trafic reseau (suspicion minage)";
    elseif z_vec(6) > 3.5 && z_vec(4) < 1.5
        cause = "Hausse sonore sans acceleration ventilateur (usure roulement probable)";
    elseif ~isnan(rul_dk) && rul_dk < 90
        cause = "Saturation rapide de l'espace Datastore (purge ou extension requise)";
    elseif ~isnan(rul_rm) && rul_rm < 90
        cause = "Saturation rapide du Swap memoire (fuite memoire ou surcharge VM)";
    elseif pente_temp > 0.25 || z_vec(3) > 3.5 || (~isnan(rul_th) && rul_th < 90)
        cause = "Derive thermique persistante (obstruction flux d'air ou refroidissement)";
    else
        cause = "Rupture de correlation multivariee detectee entre les capteurs";
    end
end

function [son_moy, son_max, source] = recuperer_son_esp32(horodatage, vent, cpu, utiliser_supabase, fichier_son_csv)
    N = numel(horodatage);

    % 1. Priorite au fichier CSV local mesures_son_cri_rows.csv (alignement exact et reproductible)
    if ~isempty(fichier_son_csv) && isfile(fichier_son_csv)
        try
            opts = detectImportOptions(fichier_son_csv, 'Delimiter', ',', 'DecimalSeparator', '.');
            opts.VariableNamingRule = 'preserve';
            for col_txt = {'date', 'heure'}
                if any(strcmp(opts.VariableNames, col_txt{1}))
                    opts = setvartype(opts, col_txt{1}, 'string');
                end
            end
            Ts = readtable(fichier_son_csv, opts);
            Ts.Properties.VariableNames = erase(Ts.Properties.VariableNames, char(65279));

            db_raw = lire_col_num(Ts, 'son_db');
            dt_raw = parser_date_heure_table(Ts);
            dh_key = strtrim(string(Ts.date)) + "|" + strtrim(string(Ts.heure));

            valide = isfinite(db_raw) & (db_raw >= 15) & (db_raw <= 120) & ~isnat(dt_raw);
            dt_raw = dt_raw(valide);
            db_raw = db_raw(valide);
            dh_key = dh_key(valide);

            % Deduplication sur (date, heure) en conservant la derniere mesure recue
            [~, idx_u] = unique(dh_key, 'last');
            dt_sup = dt_raw(idx_u);
            db_sup = db_raw(idx_u);
            [dt_sup, ord] = sort(dt_sup);
            db_sup = db_sup(ord);

            if numel(db_sup) >= 10
                [son_moy, son_max, nb_match] = aligner_son_sur_grille(horodatage, dt_sup, db_sup);
                if nb_match >= 5
                    source = sprintf('CSV ESP32 deduplique (%d/%d fenetres)', nb_match, N);
                    return;
                end
            end
        catch
        end
    end

    % 2. Sinon tentative via Supabase (tri par id.desc et deduplication date|heure)
    if utiliser_supabase
        SUPABASE_URL = 'https://dpmtkovjdzoptvsruzpn.supabase.co';
        SUPABASE_KEY = 'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6ImRwbXRrb3ZqZHpvcHR2c3J1enBuIiwicm9sZSI6ImFub24iLCJpYXQiOjE3OTcyNjc1OTMsImV4cCI6MjExMjg0MzU5M30.mNd6N7ygFXY4ZiUgVY2NF38yBe8pI0pIAsjbuCduwG8';
        try
            opts = weboptions('Timeout', 4, 'HeaderFields', { ...
                'apikey', SUPABASE_KEY; 'Authorization', ['Bearer ' SUPABASE_KEY]});
            url = [SUPABASE_URL '/rest/v1/mesures_son_cri?select=id,date,heure,son_db&order=id.desc&limit=1500'];
            data = webread(url, opts);

            if isstruct(data) && numel(data) >= 10
                data = flip(data(:));
                M = numel(data);
                dt_str = strings(M, 1);
                dh_key = strings(M, 1);
                db_raw = nan(M, 1);
                for j = 1:M
                    if isfield(data, 'son_db') && ~isempty(data(j).son_db)
                        db_raw(j) = double(data(j).son_db);
                    end
                    d_j = string(data(j).date);
                    h_j = string(data(j).heure);
                    dt_str(j) = d_j + " " + h_j;
                    dh_key(j) = d_j + "|" + h_j;
                end
                valide = isfinite(db_raw) & (db_raw >= 15) & (db_raw <= 120);
                dt_sup = datetime(dt_str(valide), 'InputFormat', 'yyyy-MM-dd HH:mm:ss');
                db_sup = db_raw(valide);
                dh_key = dh_key(valide);

                [~, idx_u] = unique(dh_key, 'last');
                dt_sup = dt_sup(idx_u);
                db_sup = db_sup(idx_u);
                [dt_sup, ord] = sort(dt_sup);
                db_sup = db_sup(ord);

                [son_moy, son_max, nb_match] = aligner_son_sur_grille(horodatage, dt_sup, db_sup);
                if nb_match >= 5
                    source = sprintf('Supabase ESP32 synchronise (%d fenetres)', nb_match);
                    return;
                elseif ~isempty(db_sup)
                    idx_rep = mod((0:N-1)', numel(db_sup)) + 1;
                    son_moy = db_sup(idx_rep);
                    son_max = son_moy + 1.2;
                    source = sprintf('Supabase ESP32 reel (%d mesures)', numel(db_sup));
                    return;
                end
            end
        catch
        end
    end

    % 3. Repli acoustique calibre hors ligne (RandStream local sans effet de bord sur rng global)
    stream = RandStream('mt19937ar', 'Seed', 7);
    vent_s = vent; vent_s(~isfinite(vent_s)) = 31.0;
    cpu_s  = cpu;  cpu_s(~isfinite(cpu_s))   = 0.5;
    son_moy = round(41.5 + 1.8 * (vent_s - 31.0) + 0.45 * cpu_s + 0.4 * randn(stream, N, 1), 1);
    son_max = son_moy + round(abs(0.8 * randn(stream, N, 1)), 1);
    source = 'Profil acoustique calibre (hors ligne)';
end

function [son_moy, son_max, nb_match] = aligner_son_sur_grille(horodatage, dt_sup, db_sup)
    N = numel(horodatage);
    son_moy = nan(N, 1);
    son_max = nan(N, 1);
    nb_match = 0;

    t_grid_s = seconds(horodatage - horodatage(1));
    t_sup_s  = seconds(dt_sup - horodatage(1));

    % Fenetrage rapide par indice grace au tri chronologique
    j_debut = 1;
    M = numel(t_sup_s);
    for i = 1:N
        tg = t_grid_s(i);
        while j_debut <= M && t_sup_s(j_debut) < tg - 10
            j_debut = j_debut + 1;
        end
        j_fin = j_debut;
        while j_fin <= M && t_sup_s(j_fin) <= tg + 10
            j_fin = j_fin + 1;
        end
        if j_fin > j_debut
            seg = db_sup(j_debut:(j_fin - 1));
            son_moy(i) = mean(seg);
            son_max(i) = max(seg);
            nb_match = nb_match + 1;
        end
    end

    if nb_match >= 1
        idx_v = (1:N)';
        son_moy = interpoler_signal(idx_v, son_moy, idx_v);
        son_max = interpoler_signal(idx_v, son_max, idx_v);
    end
end