function DashboardServeurCRI()
% DASHBOARDSERVEURCRI
% Tableau de bord hybride de supervision du serveur CRI (Direct / Rejeu CSV)
% avec synchronisation Supabase conforme aux 39 colonnes exactes de public.etat_courant_cri.
%
% Dependances locales (meme dossier) :
%   - analyser_serveur_cri.m
%   - benchmark_modeles_cri.m (optionnel au demarrage)
%   - mesures-avancees-serveur-20261216-2226.csv
%   - mesures_son_cri_rows.csv (optionnel)

    % --- Configuration Supabase (cle publique anon identique a src/lib/supabase.ts) ---
    SUPA_URL = 'https://dpmtkovjdzoptvsruzpn.supabase.co';
    SUPA_KEY = 'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6ImRwbXRrb3ZqZHpvcHR2c3J1enBuIiwicm9sZSI6ImFub24iLCJpYXQiOjE3OTcyNjc1OTMsImV4cCI6MjExMjg0MzU5M30.mNd6N7ygFXY4ZiUgVY2NF38yBe8pI0pIAsjbuCduwG8';
    CSV_SRV  = 'mesures-avancees-serveur-20261216-2226.csv';
    CSV_SON  = 'mesures_son_cri_rows.csv';

    MAX_LIVE_BUF    = 300;
    PERIODE_TICK_S  = 2.0;   % Compatible avec PC_STALE_MS = 15 s cote site web
    CADENCE_HISTO_S = 10.0;  % Insertion dans surveillance_serveur_cri toutes les 10 s
    CADENCE_ESP32_S = 2.0;   % Lecture mesures_son_cri
    CADENCE_CMD_S   = 3.0;   % Lecture commande_serveur_cri

    % --- Etat global partage ---
    S = struct();
    S.en_cours                = true;
    S.tick_en_cours           = false;
    S.data_mode               = 'rejeu_reel';   % 'rejeu_reel' ou 'direct'
    S.son_mode                = 'archive';      % 'archive' ou 'live'
    S.scenario                = 'normal';
    S.vitesse                 = 1;
    S.idx_k                   = 1;
    S.t0_utc                  = datetime('now', 'TimeZone', 'UTC');
    S.dernier_envoi_histo_tic = [];
    S.dernier_esp32_tic       = [];
    S.dernier_cmd_tic         = [];
    S.esp32_last_id           = 0;
    S.esp32_fifo              = struct('son_db', {}, 'heure', {}, 'dt_utc', {});
    S.esp32_son_lisse         = NaN;
    S.esp32_derniere_val      = NaN;
    S.esp32_derniere_heure    = '--:--:--';
    S.esp32_derniere_tic      = [];
    S.cmd_active_sig          = '';
    S.live_buf_t              = double.empty(0, 1);
    S.live_buf_cpu            = double.empty(0, 1);
    S.live_buf_puiss          = double.empty(0, 1);
    S.live_buf_temp           = double.empty(0, 1);
    S.live_buf_vent           = double.empty(0, 1);
    S.live_buf_son            = double.empty(0, 1);
    S.live_buf_son_lisse      = double.empty(0, 1);
    S.live_buf_mahal          = double.empty(0, 1);
    S.live_buf_brut           = false(0, 1);
    S.tmr                     = [];

    % --- Chargement initial du modele calibre sur 24 h saines ---
    S.res_base = charger_donnees('normal', []);
    S.res      = S.res_base;
    S.hist_brut_alerte = (S.res.score_mahal > S.res.seuil_mahal) | (S.res.score_cyber > S.res.seuil_cyber);

    if exist('benchmark_modeles_cri', 'file') == 2
        try
            benchmark_modeles_cri(true);
        catch ME_b
            warning('DashboardServeurCRI:Benchmark', '%s', ['Benchmark ignore au demarrage : ' ME_b.message]);
        end
    end

    % --- Interface graphique ---
    SCENARIO_LIST = { ...
        'normal', 'panne_thermique', 'usure_ventilateur', 'saturation_stockage', ...
        'cyber_minage', 'cyber_ddos', 'cyber_bruteforce'};

    C_BG  = [0.04 0.07 0.12];
    C_PAN = [0.09 0.13 0.21];
    C_CPU = [0.28 0.78 1.00];
    C_PWR = [0.98 0.72 0.28];
    C_SON = [0.55 0.68 0.85];
    C_SNL = [0.20 0.90 0.68];
    C_TMP = [1.00 0.48 0.38];
    C_VNT = [0.55 0.88 0.95];
    C_ALR = [1.00 0.42 0.42];

    fig = uifigure('Name', 'Supervision Serveur CRI - Hybride Supabase', ...
        'Position', [60 40 1320 800], 'Color', C_BG, ...
        'CloseRequestFcn', @(~, ~) fermer_proprement());

    glRoot = uigridlayout(fig, [4 1]);
    glRoot.RowHeight = {52, 44, 170, '1x'};
    glRoot.Padding = [12 12 12 12];
    glRoot.RowSpacing = 8;
    glRoot.BackgroundColor = C_BG;

    % Barre d'en-tete
    pnlTop = uipanel(glRoot, 'BackgroundColor', C_PAN, 'BorderType', 'none');
    glTop = uigridlayout(pnlTop, [1 3]);
    glTop.ColumnWidth = {'1x', 260, 260};
    glTop.BackgroundColor = C_PAN;
    uilabel(glTop, 'Text', 'Supervision Predictive Serveur CRI', ...
        'FontSize', 20, 'FontWeight', 'bold', 'FontColor', [0.94 0.96 1.0]);
    lblStatut = uilabel(glTop, 'Text', 'Initialisation...', ...
        'FontSize', 15, 'FontWeight', 'bold', 'FontColor', [0.55 0.85 0.65], ...
        'HorizontalAlignment', 'right');
    lblSync = uilabel(glTop, 'Text', 'Web : en attente', ...
        'FontSize', 12, 'FontColor', [0.75 0.82 0.92], ...
        'HorizontalAlignment', 'right');

    % Barre de controles
    pnlCtrl = uipanel(glRoot, 'BackgroundColor', C_PAN, 'BorderType', 'none');
    glCtrl = uigridlayout(pnlCtrl, [1 8]);
    glCtrl.ColumnWidth = {95, 130, 150, 185, 85, 110, 110, '1x'};
    glCtrl.Padding = [8 6 8 6];
    glCtrl.BackgroundColor = C_PAN;

    btnPlay = uibutton(glCtrl, 'Text', 'Pause', 'FontWeight', 'bold', ...
        'BackgroundColor', [0.20 0.45 0.80], 'FontColor', [1 1 1], ...
        'ButtonPushedFcn', @(~, ~) on_bouton_play());
    ddMode = uidropdown(glCtrl, 'Items', {'Rejeu reel', 'Direct'}, ...
        'ItemsData', {'rejeu_reel', 'direct'}, 'Value', S.data_mode, ...
        'ValueChangedFcn', @(src, ~) on_change_mode(src));
    ddSon = uidropdown(glCtrl, 'Items', {'Son archive', 'Son ESP32 live'}, ...
        'ItemsData', {'archive', 'live'}, 'Value', S.son_mode, ...
        'ValueChangedFcn', @(src, ~) on_change_son_mode(src));
    ddScenario = uidropdown(glCtrl, 'Items', { ...
        'Normal', 'Derive thermique', 'Usure ventilateur', 'Saturation stockage', ...
        'Minage CPU', 'DDoS', 'Force brute SSH'}, ...
        'ItemsData', SCENARIO_LIST, 'Value', S.scenario, ...
        'ValueChangedFcn', @(src, ~) on_change_scenario(src));
    ddVitesse = uidropdown(glCtrl, 'Items', {'x1', 'x2', 'x5', 'x10'}, ...
        'ItemsData', {1, 2, 5, 10}, 'Value', S.vitesse, ...
        'ValueChangedFcn', @(src, ~) on_change_vitesse(src));
    uibutton(glCtrl, 'Text', 'Recalibrer', 'ButtonPushedFcn', @(~, ~) on_bouton_recalibrer());
    uibutton(glCtrl, 'Text', 'Export CSV', 'ButtonPushedFcn', @(~, ~) on_bouton_export());
    lblHeure = uilabel(glCtrl, 'Text', '--', 'FontColor', [0.80 0.86 0.95], ...
        'HorizontalAlignment', 'right', 'FontSize', 12);

    % Bandeau KPI (2 lignes x 5 colonnes)
    glKpi = uigridlayout(glRoot, [2 5]);
    glKpi.Padding = [0 0 0 0];
    glKpi.ColumnSpacing = 8;
    glKpi.RowSpacing = 8;
    glKpi.RowHeight = {'1x', '1x'};
    glKpi.BackgroundColor = C_BG;

    kpiCpu   = creer_carte_kpi(glKpi, 'CPU / Puissance');
    kpiTemp  = creer_carte_kpi(glKpi, 'Temp. stockage / Vent.');
    kpiNet   = creer_carte_kpi(glKpi, 'Reseau (In / Out)');
    kpiDisk  = creer_carte_kpi(glKpi, 'Disque / Swap RAM');
    kpiSon   = creer_carte_kpi(glKpi, 'Acoustique ESP32');
    kpiMahal = creer_carte_kpi(glKpi, 'Score Mahalanobis');
    kpiCyber = creer_carte_kpi(glKpi, 'Score Cyber / SSH');
    kpiRul   = creer_carte_kpi(glKpi, 'RUL Globale');
    kpiSante = creer_carte_kpi(glKpi, 'Indice de sante');
    kpiEtat  = creer_carte_kpi(glKpi, 'Etat / Cause');

    % Graphiques temps reel : les lignes sont creees une seule fois,
    % puis seules leurs donnees sont mises a jour (rapide, sans clignotement).
    glPlots = uigridlayout(glRoot, [2 2]);
    glPlots.Padding = [0 0 0 0];
    glPlots.ColumnSpacing = 8;
    glPlots.RowSpacing = 8;
    glPlots.BackgroundColor = C_BG;

    ax1 = uiaxes(glPlots);
    styler_axes(ax1, 'Charge CPU et Puissance');
    yyaxis(ax1, 'left');
    hCpu  = plot(ax1, NaN, NaN, 'LineWidth', 1.5, 'Color', C_CPU);
    ylabel(ax1, 'CPU (GHz)');
    yyaxis(ax1, 'right');
    hPuis = plot(ax1, NaN, NaN, 'LineWidth', 1.3, 'Color', C_PWR);
    ylabel(ax1, 'Puissance (W)');
    ax1.YAxis(1).Color = C_CPU;
    ax1.YAxis(2).Color = C_PWR;

    ax2 = uiaxes(glPlots);
    styler_axes(ax2, 'Acoustique ESP32 (brute et lissee)');
    ylabel(ax2, 'dB');
    hSon  = plot(ax2, NaN, NaN, 'LineWidth', 1.0, 'Color', C_SON);
    hold(ax2, 'on');
    hSonL = plot(ax2, NaN, NaN, 'LineWidth', 1.6, 'Color', C_SNL);
    hold(ax2, 'off');

    ax3 = uiaxes(glPlots);
    styler_axes(ax3, 'Score de Mahalanobis multivarie');
    ylabel(ax3, 'Distance');
    hMah = area(ax3, [0 1], [0 0], 'FaceColor', [0.25 0.58 0.95], ...
        'FaceAlpha', 0.30, 'EdgeColor', [0.35 0.72 1.0]);
    hold(ax3, 'on');
    hSeuil = yline(ax3, 1, '--', 'Seuil', 'Color', C_ALR, 'LineWidth', 1.2);
    hold(ax3, 'off');

    ax4 = uiaxes(glPlots);
    styler_axes(ax4, 'Thermique et Ventilation');
    yyaxis(ax4, 'left');
    hTmp = plot(ax4, NaN, NaN, 'LineWidth', 1.5, 'Color', C_TMP);
    hold(ax4, 'on');
    hCrit = yline(ax4, 100, '--', 'Critique', 'Color', C_ALR, 'LineWidth', 1.0);
    ylabel(ax4, 'Temp (C)');
    yyaxis(ax4, 'right');
    hVnt = plot(ax4, NaN, NaN, 'LineWidth', 1.2, 'Color', C_VNT);
    ylabel(ax4, 'Vent. (%)');
    ax4.YAxis(1).Color = C_TMP;
    ax4.YAxis(2).Color = C_VNT;

    % --- Premier tick immediat puis demarrage du timer ---
    pas_supervision();

    S.tmr = timer( ...
        'Name', 'TimerDashboardServeurCRI', ...
        'ExecutionMode', 'fixedSpacing', ...
        'BusyMode', 'drop', ...
        'Period', PERIODE_TICK_S, ...
        'TimerFcn', @(~, ~) pas_supervision());
    start(S.tmr);

    % ================= FONCTIONS IMBRIQUEES =================

    function r = charger_donnees(scenario, idx_debut_force)
        r = analyser_serveur_cri(CSV_SRV, scenario, false, CSV_SON, idx_debut_force);
    end

    function on_bouton_play()
        S.en_cours = ~S.en_cours;
        btnPlay.Text = ternaire(S.en_cours, 'Pause', 'Reprendre');
    end

    function on_bouton_recalibrer()
        S.idx_k = 1;
        S.res_base = charger_donnees('normal', []);
        S.res = charger_donnees(S.scenario, []);
        S.hist_brut_alerte = (S.res.score_mahal > S.res.seuil_mahal) | (S.res.score_cyber > S.res.seuil_cyber);
        S.live_buf_t = double.empty(0, 1);
        S.live_buf_cpu = double.empty(0, 1);
        S.live_buf_puiss = double.empty(0, 1);
        S.live_buf_temp = double.empty(0, 1);
        S.live_buf_vent = double.empty(0, 1);
        S.live_buf_son = double.empty(0, 1);
        S.live_buf_son_lisse = double.empty(0, 1);
        S.live_buf_mahal = double.empty(0, 1);
        S.live_buf_brut = false(0, 1);
    end

    function on_bouton_export()
        try
            r = S.res;
            nom = sprintf('export_supervision_cri_%s.csv', char(datetime('now', 'Format', 'yyyyMMdd_HHmmss')));
            T_exp = table(r.t, r.cpu, r.puiss, r.temp, r.vent, r.net_in, r.net_out, ...
                r.disk_go, r.ram_swap, r.son_moy, r.ssh_echec, r.score_mahal, r.score_cyber, ...
                r.rul_globale, r.indice_sante, r.etat_alerte, ...
                'VariableNames', {'t_s','cpu_ghz','puissance_w','temp_c','vent_pct', ...
                'net_in_mbps','net_out_mbps','disk_go','ram_swap_mo','son_db', ...
                'ssh_echec_min','score_mahal','score_cyber','rul_globale_min', ...
                'indice_sante','etat_code'});
            writetable(T_exp, nom);
            lblSync.Text = ['Export OK : ' nom];
        catch ME_e
            warning('DashboardServeurCRI:Export', '%s', ME_e.message);
        end
    end

    function on_change_mode(src)
        S.data_mode = char(src.Value);
        ecrire_commande_web(SUPA_URL, SUPA_KEY, S.data_mode, S.son_mode, S.scenario);
    end

    function on_change_son_mode(src)
        S.son_mode = char(src.Value);
        ecrire_commande_web(SUPA_URL, SUPA_KEY, S.data_mode, S.son_mode, S.scenario);
    end

    function on_change_scenario(src)
        S.scenario = char(src.Value);
        if strcmp(S.data_mode, 'rejeu_reel')
            S.res = charger_donnees(S.scenario, S.idx_k);
            S.hist_brut_alerte = (S.res.score_mahal > S.res.seuil_mahal) | (S.res.score_cyber > S.res.seuil_cyber);
            S.idx_k = max(1, min(S.idx_k, numel(S.res.t)));
        end
        ecrire_commande_web(SUPA_URL, SUPA_KEY, S.data_mode, S.son_mode, S.scenario);
    end

    function on_change_vitesse(src)
        S.vitesse = double(src.Value);
    end

    function liberer_tick()
        S.tick_en_cours = false;
    end

    function pas_supervision()
        try
            pas_supervision_core();
        catch ME_t
            S.tick_en_cours = false;
            try
                lblSync.Text = ['Erreur : ' ME_t.message];
                lblSync.FontColor = [1.0 0.45 0.45];
            catch
            end
            if ~isfield(S, 'derniere_err') || ~strcmp(S.derniere_err, ME_t.message)
                S.derniere_err = ME_t.message;
                warning('DashboardServeurCRI:Tick', '%s', ME_t.message);
            end
        end
    end

    function pas_supervision_core()
        if S.tick_en_cours || ~isvalid(fig)
            return;
        end
        S.tick_en_cours = true;
        c_cleanup = onCleanup(@() liberer_tick()); %#ok<NASGU>

        if ~S.en_cours
            return;
        end

        % 1. Lecture periodique des commandes distantes depuis le site web
        if isempty(S.dernier_cmd_tic) || toc(S.dernier_cmd_tic) >= CADENCE_CMD_S
            S.dernier_cmd_tic = tic;
            [cmd, cmd_ok] = lire_commande_web(SUPA_URL, SUPA_KEY);
            if cmd_ok
                c_mode = sanitiser_champ_texte(champ_gen(cmd, 'data_mode', S.data_mode), S.data_mode);
                c_sc   = sanitiser_champ_texte(champ_gen(cmd, 'scenario', S.scenario), S.scenario);
                if isfield(cmd, 'esp32_live') && ~isempty(cmd.esp32_live)
                    c_son = ternaire(sanitiser_champ_bool(cmd.esp32_live, false), 'live', 'archive');
                else
                    c_son = S.son_mode;
                end
                sig = [c_mode '|' c_son '|' c_sc];
                if ~strcmp(sig, S.cmd_active_sig)
                    S.cmd_active_sig = sig;
                    if ismember(c_mode, {'rejeu_reel', 'direct'}) && ~strcmp(c_mode, S.data_mode)
                        S.data_mode = c_mode;
                        ddMode.Value = c_mode;
                    end
                    if ismember(c_son, {'archive', 'live'}) && ~strcmp(c_son, S.son_mode)
                        S.son_mode = c_son;
                        ddSon.Value = c_son;
                    end
                    if ismember(c_sc, SCENARIO_LIST) && ~strcmp(c_sc, S.scenario)
                        S.scenario = c_sc;
                        ddScenario.Value = c_sc;
                        if strcmp(S.data_mode, 'rejeu_reel')
                            S.res = charger_donnees(S.scenario, S.idx_k);
                            S.hist_brut_alerte = (S.res.score_mahal > S.res.seuil_mahal) | (S.res.score_cyber > S.res.seuil_cyber);
                        end
                    end
                end
            end
        end

        % 2. Lecture periodique de l'audio ESP32 (si son_mode = 'live' ou mode direct)
        if strcmp(S.son_mode, 'live') || strcmp(S.data_mode, 'direct')
            if isempty(S.dernier_esp32_tic) || toc(S.dernier_esp32_tic) >= CADENCE_ESP32_S
                S.dernier_esp32_tic = tic;
                [S.esp32_fifo, S.esp32_last_id, S.esp32_son_lisse, ...
                    S.esp32_derniere_val, S.esp32_derniere_heure, S.esp32_derniere_tic] = ...
                    charger_paquet_esp32_fifo(SUPA_URL, SUPA_KEY, S.esp32_fifo, ...
                    S.esp32_last_id, S.esp32_son_lisse, S.esp32_derniere_val, ...
                    S.esp32_derniere_heure, S.esp32_derniere_tic);
            end
        end

        son_live_ok = ~isempty(S.esp32_derniere_tic) && toc(S.esp32_derniere_tic) < 8.0 && isfinite(S.esp32_derniere_val);

        % 3. Cadence d'archivage dans surveillance_serveur_cri
        envoyer_histo = isempty(S.dernier_envoi_histo_tic) || toc(S.dernier_envoi_histo_tic) >= CADENCE_HISTO_S;
        pc_ts_now = char(datetime('now', 'Format', 'uuuu-MM-dd HH:mm:ss'));

        % 4. Preparation du payload selon le mode actif
        if strcmp(S.data_mode, 'direct')
            [live, live_ok, dt_live] = lire_serveur_live(SUPA_URL, SUPA_KEY);
            if ~live_ok
                p_live = construire_payload_deconnecte(S.data_mode, S.son_mode, S.scenario, ...
                    'Aucune mesure recente dans mesures_serveur_live_cri (< 120 s).');
                t_sync = tic;
                [ok_c, ~] = synchroniser_supabase_hybride(SUPA_URL, SUPA_KEY, p_live, false);
                ms_c = round(toc(t_sync) * 1000);
                maj_statut_ui('Serveur hors ligne', ok_c, ms_c, pc_ts_now);
                kpiEtat.Value.Text = 'Hors ligne';
                kpiEtat.Sub.Text   = 'Attente mesures_serveur_live_cri';
                return;
            end

            cpu_v     = champ_num(live, 'cpu_utilise_ghz', NaN);
            puiss_v   = champ_num(live, 'puissance_w', champ_num(live, 'energie_wh', NaN) * 180.0);
            temp_v    = champ_num(live, 'temp_stockage_max_c', champ_num(live, 'temp_max_c', NaN));
            vent_v    = champ_num(live, 'ventilateur_max_pct', NaN);
            net_in_v  = champ_num(live, 'reseau_entrant_mbit_s', NaN);
            net_out_v = champ_num(live, 'reseau_sortant_mbit_s', NaN);
            disk_v    = champ_num(live, 'datastore_libre_go', NaN);
            swap_v    = champ_num(live, 'ram_swap_mo', NaN);
            ssh_v     = champ_num(live, 'ssh_echec_min', 0);

            son_v   = ternaire(son_live_ok, S.esp32_derniere_val, NaN);
            son_m   = ternaire(son_live_ok, son_v, S.res_base.mu_ref(6));
            son_ts  = NaN;
            if son_live_ok
                son_ts = round(seconds(datetime('now', 'TimeZone', 'UTC') - S.t0_utc));
            end
            son_src = ternaire(son_live_ok, sprintf('ESP32 Live (%s)', S.esp32_derniere_heure), 'ESP32 indisponible');

            % Score de Mahalanobis sur les 7 canaux calibres
            x_now = [cpu_v, puiss_v, temp_v, vent_v, net_in_v, son_m, ssh_v];
            z_now = (x_now - S.res_base.mu_ref) ./ max(S.res_base.sig_ref, 1e-3);
            z_now(~isfinite(z_now)) = 0;
            mahal_v = sqrt(max(0, (z_now * S.res_base.inv_cov) * z_now'));
            seuil_m = S.res_base.seuil_mahal;
            % Meme formule que analyser_serveur_cri pour que le seuil cyber (3.5) reste comparable
            cyber_v = max(0, z_now(1) - 0.6 * max(0, z_now(5))) ...
                    + 0.7 * max(0, z_now(5) - 3.0) ...
                    + 0.8 * max(0, z_now(7) - 2.5);

            t_rel_s = seconds(datetime('now', 'TimeZone', 'UTC') - S.t0_utc);
            t_min_v = t_rel_s / 60.0;

            % Tampon glissant pour graphiques et pente thermique
            S.live_buf_t(end+1, 1)     = t_min_v;
            S.live_buf_cpu(end+1, 1)   = cpu_v;
            S.live_buf_puiss(end+1, 1) = puiss_v;
            S.live_buf_temp(end+1, 1)  = temp_v;
            S.live_buf_vent(end+1, 1)  = vent_v;
            S.live_buf_son(end+1, 1)   = son_v;
            if son_live_ok && isfinite(S.esp32_son_lisse)
                S.live_buf_son_lisse(end+1, 1) = S.esp32_son_lisse;
            else
                S.live_buf_son_lisse(end+1, 1) = NaN;
            end
            S.live_buf_mahal(end+1, 1) = mahal_v;
            alerte_brut = (mahal_v > seuil_m) || (cyber_v > S.res_base.seuil_cyber);
            S.live_buf_brut(end+1, 1)  = alerte_brut;

            if numel(S.live_buf_t) > MAX_LIVE_BUF
                S.live_buf_t         = S.live_buf_t(end-MAX_LIVE_BUF+1:end);
                S.live_buf_cpu       = S.live_buf_cpu(end-MAX_LIVE_BUF+1:end);
                S.live_buf_puiss     = S.live_buf_puiss(end-MAX_LIVE_BUF+1:end);
                S.live_buf_temp      = S.live_buf_temp(end-MAX_LIVE_BUF+1:end);
                S.live_buf_vent      = S.live_buf_vent(end-MAX_LIVE_BUF+1:end);
                S.live_buf_son       = S.live_buf_son(end-MAX_LIVE_BUF+1:end);
                S.live_buf_son_lisse = S.live_buf_son_lisse(end-MAX_LIVE_BUF+1:end);
                S.live_buf_mahal     = S.live_buf_mahal(end-MAX_LIVE_BUF+1:end);
                S.live_buf_brut      = S.live_buf_brut(end-MAX_LIVE_BUF+1:end);
            end

            % Estimation simple de la pente thermique et de la RUL
            pente_v = 0;
            rul_th  = NaN;
            if numel(S.live_buf_t) >= 5
                idx_w = max(1, numel(S.live_buf_t)-14):numel(S.live_buf_t);
                tw = S.live_buf_t(idx_w);
                yw = S.live_buf_temp(idx_w);
                m_ok = isfinite(tw) & isfinite(yw);
                if sum(m_ok) >= 3 && (max(tw(m_ok)) - min(tw(m_ok))) > 0.05
                    pf = polyfit(tw(m_ok) - max(tw(m_ok)), yw(m_ok), 1);
                    pente_v = pf(1);
                    if pente_v > 0.05 && isfinite(temp_v) && temp_v < S.res_base.TEMP_CRITIQUE
                        rul_th = (S.res_base.TEMP_CRITIQUE - temp_v) / pente_v;
                    end
                end
            end
            rul_bas  = ternaire(isfinite(rul_th), max(0, rul_th * 0.8), NaN);
            rul_haut = ternaire(isfinite(rul_th), rul_th * 1.25, NaN);
            rul_st   = NaN;
            rul_me   = NaN;
            rul_gl   = rul_th;
            comp_c   = ternaire(isfinite(rul_gl), 'Thermique', 'Aucun');

            nb = numel(S.live_buf_brut);
            if ~alerte_brut
                etat_code = 0; etat_txt = 'Normal'; cause_txt = 'Fonctionnement nominal';
            elseif nb >= 3 && all(S.live_buf_brut(end-2:end)) && (mahal_v > 1.5 * seuil_m || cyber_v > 1.5 * S.res_base.seuil_cyber)
                etat_code = 2; etat_txt = 'Alerte critique'; cause_txt = 'Anomalie multivariee confirmee';
            else
                etat_code = 1; etat_txt = 'Vigilance'; cause_txt = 'Ecart statistique detecte';
            end
            sante_v = max(0, min(100, round(100 - max(0, mahal_v - 1) * 14)));

            details = struct( ...
                'ram_pct', champ_num(live, 'ram_pct', NaN), ...
                'datastore_libre_min_pct', champ_num(live, 'datastore_libre_min_pct', NaN), ...
                'temp_max_c', champ_num(live, 'temp_max_c', temp_v), ...
                'alarmes', champ_gen(live, 'alarmes', 0));

            mes_ts  = char(dt_live, 'uuuu-MM-dd HH:mm:ss');
            t_label = formater_temps_relatif(dt_live);

            p_live = assembler_payload( ...
                pc_ts_now, t_min_v, cpu_v, puiss_v, temp_v, vent_v, ...
                net_in_v, net_out_v, disk_v, S.res_base.disk_ref_go, swap_v, ssh_v, ...
                son_v, son_ts, son_src, mahal_v, seuil_m, cyber_v, ...
                rul_th, rul_bas, rul_haut, rul_st, rul_me, rul_gl, comp_c, pente_v, ...
                sante_v, etat_code, etat_txt, cause_txt, S.scenario, ...
                S.data_mode, S.son_mode, true, mes_ts, t_label, details);

            t_sync = tic;
            [ok_c, ~] = synchroniser_supabase_hybride(SUPA_URL, SUPA_KEY, p_live, envoyer_histo);
            ms_c = round(toc(t_sync) * 1000);
            if envoyer_histo && ok_c
                S.dernier_envoi_histo_tic = tic;
            end

            maj_statut_ui(etat_txt, ok_c, ms_c, mes_ts);
            maj_kpis(cpu_v, puiss_v, temp_v, vent_v, net_in_v, net_out_v, disk_v, swap_v, ssh_v, ...
                son_v, son_live_ok, son_src, mahal_v, seuil_m, cyber_v, ...
                rul_th, rul_st, rul_me, rul_gl, comp_c, pente_v, sante_v, etat_code, cause_txt, t_label);
            maj_graphes(S.live_buf_t, S.live_buf_cpu, S.live_buf_puiss, S.live_buf_temp, ...
                S.live_buf_vent, S.live_buf_son, S.live_buf_son_lisse, S.live_buf_mahal, ...
                seuil_m, rul_th, rul_bas, rul_haut, S.res_base.TEMP_CRITIQUE);
        else
            % --- Mode REJEU REEL (CSV) ---
            r = S.res;
            N = numel(r.t);
            k = max(1, min(S.idx_k, N));

            cpu_v     = r.cpu(k);
            puiss_v   = r.puiss(k);
            temp_v    = r.temp(k);
            vent_v    = r.vent(k);
            net_in_v  = r.net_in(k);
            net_out_v = r.net_out(k);
            disk_v    = r.disk_go(k);
            swap_v    = r.ram_swap(k);
            ssh_v     = r.ssh_echec(k);
            t_min_v   = r.t(k) / 60.0;

            if strcmp(S.son_mode, 'live') && son_live_ok
                son_v       = S.esp32_derniere_val;
                son_ts      = round(seconds(datetime('now', 'TimeZone', 'UTC') - S.t0_utc));
                son_src     = sprintf('ESP32 Live (%s)', S.esp32_derniere_heure);
                son_ok_disp = true;
            else
                son_v       = r.son_moy(k);
                son_ts      = round(r.t(k));
                son_src     = sanitiser_champ_texte(r.source_son, 'Archive CSV');
                son_ok_disp = isfinite(son_v);
            end

            mahal_v   = r.score_mahal(k);
            seuil_m   = r.seuil_mahal;
            cyber_v   = r.score_cyber(k);
            rul_th    = r.rul_thermique(k);
            rul_bas   = r.rul_bas(k);
            rul_haut  = r.rul_haut(k);
            rul_st    = r.rul_stockage(k);
            rul_me    = r.rul_memoire(k);
            rul_gl    = r.rul_globale(k);
            comp_c    = sanitiser_champ_texte(r.comp_critique(k), 'Aucun');
            pente_v   = r.pente_C_min(k);
            sante_v   = r.indice_sante(k);
            etat_code = r.etat_alerte(k);
            cause_txt = sanitiser_champ_texte(r.causes(k), 'Fonctionnement nominal');

            if etat_code >= 2
                etat_txt = 'Alerte critique';
            elseif etat_code == 1
                etat_txt = 'Vigilance';
            else
                etat_txt = 'Normal';
            end

            dt_ref  = r.horodatage(k);
            mes_ts  = char(dt_ref, 'uuuu-MM-dd HH:mm:ss');
            t_label = formater_temps_relatif(dt_ref);
            details = extraire_chassis_k(r.chassis, k);

            p_live = assembler_payload( ...
                pc_ts_now, t_min_v, cpu_v, puiss_v, temp_v, vent_v, ...
                net_in_v, net_out_v, disk_v, r.disk_ref_go, swap_v, ssh_v, ...
                son_v, son_ts, son_src, mahal_v, seuil_m, cyber_v, ...
                rul_th, rul_bas, rul_haut, rul_st, rul_me, rul_gl, comp_c, pente_v, ...
                sante_v, etat_code, etat_txt, cause_txt, S.scenario, ...
                S.data_mode, S.son_mode, true, mes_ts, t_label, details);

            t_sync = tic;
            [ok_c, ~] = synchroniser_supabase_hybride(SUPA_URL, SUPA_KEY, p_live, envoyer_histo);
            ms_c = round(toc(t_sync) * 1000);
            if envoyer_histo && ok_c
                S.dernier_envoi_histo_tic = tic;
            end

            maj_statut_ui(etat_txt, ok_c, ms_c, mes_ts);
            maj_kpis(cpu_v, puiss_v, temp_v, vent_v, net_in_v, net_out_v, disk_v, swap_v, ssh_v, ...
                son_v, son_ok_disp, son_src, mahal_v, seuil_m, cyber_v, ...
                rul_th, rul_st, rul_me, rul_gl, comp_c, pente_v, sante_v, etat_code, cause_txt, t_label);

            idx_deb = max(1, k - MAX_LIVE_BUF + 1);
            maj_graphes(r.t(idx_deb:k) / 60.0, r.cpu(idx_deb:k), r.puiss(idx_deb:k), ...
                r.temp(idx_deb:k), r.vent(idx_deb:k), r.son_moy(idx_deb:k), r.son_lisse(idx_deb:k), ...
                r.score_mahal(idx_deb:k), seuil_m, rul_th, rul_bas, rul_haut, r.TEMP_CRITIQUE);

            S.idx_k = k + S.vitesse;
            if S.idx_k > N
                S.idx_k = 1;
            end
        end
    end

    function maj_statut_ui(etat_txt, ok_c, ms_c, mes_ts)
        lblStatut.Text = etat_txt;
        if contains(lower(etat_txt), 'critique')
            lblStatut.FontColor = [1.0 0.42 0.42];
        elseif contains(lower(etat_txt), 'vigilance')
            lblStatut.FontColor = [0.98 0.78 0.35];
        elseif contains(lower(etat_txt), 'hors ligne')
            lblStatut.FontColor = [0.75 0.78 0.84];
        else
            lblStatut.FontColor = [0.40 0.90 0.65];
        end
        lblSync.Text = ternaire(ok_c, sprintf('Web OK (%d ms)', ms_c), 'Web OFF (voir Warning)');
        lblSync.FontColor = ternaire(ok_c, [0.45 0.92 0.68], [1.0 0.45 0.45]);
        lblHeure.Text = mes_ts;
    end

    function maj_kpis(cpu, p_w, temp, vent, net_in, net_out, disk, swap, ssh, ...
            son_val, son_ok, son_src, mahal, seuil_m, cyber, ...
            rul_th, rul_st, rul_me, rul_gl, comp_c, pente, sante, code, cause, t_label)
        kpiCpu.Value.Text   = sprintf('%.2f GHz', cpu);
        kpiCpu.Sub.Text     = sprintf('Puissance : %.1f W', p_w);
        kpiTemp.Value.Text  = sprintf('%.1f C', temp);
        kpiTemp.Sub.Text    = sprintf('Vent. %.0f %% | %.2f C/min', vent, pente);
        kpiNet.Value.Text   = sprintf('%.1f / %.1f', net_in, net_out);
        kpiNet.Sub.Text     = 'Mbit/s (Entree / Sortie)';
        kpiDisk.Value.Text  = sprintf('%.0f Go', disk);
        kpiDisk.Sub.Text    = sprintf('Swap : %.0f Mo', swap);
        kpiSon.Value.Text   = ternaire(son_ok && isfinite(son_val), sprintf('%.1f dB', son_val), '--');
        kpiSon.Sub.Text     = char(son_src);
        kpiMahal.Value.Text = sprintf('%.2f', mahal);
        kpiMahal.Sub.Text   = sprintf('Seuil : %.2f', seuil_m);
        kpiCyber.Value.Text = sprintf('%.2f', cyber);
        kpiCyber.Sub.Text   = sprintf('Echecs SSH : %.1f /min', ssh);
        kpiRul.Value.Text   = ternaire(isnan(rul_gl), 'Stable (> 24 h)', sprintf('%.1f min', rul_gl));
        kpiRul.Sub.Text     = sprintf('Th:%.0f St:%.0f Me:%.0f (%s)', rul_th, rul_st, rul_me, char(comp_c));
        kpiSante.Value.Text = sprintf('%d / 100', round(sante));
        kpiSante.Sub.Text   = t_label;
        kpiEtat.Value.Text  = sprintf('Code %d', round(code));
        kpiEtat.Sub.Text    = char(cause);
        if code >= 2
            c_e = [1.0 0.42 0.42];
        elseif code == 1
            c_e = [0.98 0.78 0.35];
        else
            c_e = [0.40 0.90 0.65];
        end
        kpiEtat.Value.FontColor  = c_e;
        kpiMahal.Value.FontColor = ternaire(mahal > seuil_m, [1.0 0.42 0.42], [0.96 0.98 1.0]);
        kpiSante.Value.FontColor = ternaire(sante < 50, [1.0 0.42 0.42], [0.96 0.98 1.0]);
    end

    function maj_graphes(t_m, cpu, p_w, temp, vent, son, son_l, mahal, seuil_m, rul_th, rul_bas, rul_haut, t_crit)
        if isempty(t_m)
            return;
        end
        t_m = t_m(:)';
        set(hCpu,  'XData', t_m, 'YData', cpu(:)');
        set(hPuis, 'XData', t_m, 'YData', p_w(:)');
        set(hSon,  'XData', t_m, 'YData', son(:)');
        set(hSonL, 'XData', t_m, 'YData', son_l(:)');
        set(hMah,  'XData', t_m, 'YData', mahal(:)');
        set(hTmp,  'XData', t_m, 'YData', temp(:)');
        set(hVnt,  'XData', t_m, 'YData', vent(:)');
        if isfinite(seuil_m), hSeuil.Value = seuil_m; end
        if isfinite(t_crit),  hCrit.Value  = t_crit;  end

        xl = [min(t_m) max(t_m)];
        if xl(2) <= xl(1), xl(2) = xl(1) + 0.05; end
        axs = {ax1, ax2, ax3, ax4};
        for ia = 1:numel(axs)
            axs{ia}.XLim = xl;
        end

        ymax = max([mahal(:); seuil_m * 1.2; 1], [], 'omitnan');
        ax3.YLim = [0 ymax * 1.1];

        tmx = max([temp(:); t_crit], [], 'omitnan');
        tmn = min(temp(:), [], 'omitnan');
        if isfinite(tmx) && isfinite(tmn)
            yyaxis(ax4, 'left');
            ax4.YLim = [tmn - 2, tmx + 3];
        end

        if isfinite(rul_th)
            ax4.Title.String = sprintf('Thermique | RUL %.1f min [%.1f - %.1f]', rul_th, rul_bas, rul_haut);
        else
            ax4.Title.String = 'Thermique et Ventilation (Stable)';
        end
    end

    function fermer_proprement()
        try
            if ~isempty(S.tmr) && isvalid(S.tmr)
                stop(S.tmr);
                delete(S.tmr);
            end
        catch
        end
        if isvalid(fig)
            delete(fig);
        end
    end
end

% ================= SOUS-FONCTIONS LOCALES =================

function kpi = creer_carte_kpi(parent, titre)
    pnl = uipanel(parent, 'BackgroundColor', [0.10 0.14 0.22], 'BorderType', 'none');
    gl = uigridlayout(pnl, [3 1]);
    gl.RowHeight = {16, 32, 18};
    gl.Padding = [10 4 10 4];
    gl.RowSpacing = 0;
    gl.BackgroundColor = [0.10 0.14 0.22];
    uilabel(gl, 'Text', upper(titre), 'FontSize', 10, 'FontWeight', 'bold', 'FontColor', [0.58 0.68 0.82]);
    kpi.Value = uilabel(gl, 'Text', '--', 'FontSize', 20, 'FontWeight', 'bold', 'FontColor', [0.96 0.98 1.0]);
    kpi.Sub   = uilabel(gl, 'Text', '', 'FontSize', 10, 'FontColor', [0.64 0.74 0.86]);
end

function styler_axes(ax, titre)
    ax.Color = [0.07 0.10 0.17];
    try, ax.BackgroundColor = [0.04 0.07 0.12]; catch, end
    ax.XColor = [0.72 0.79 0.90];
    ax.YColor = [0.72 0.79 0.90];
    ax.GridColor = [0.55 0.65 0.80];
    ax.GridAlpha = 0.18;
    ax.FontSize = 10;
    ax.Title.String = titre;
    ax.Title.Color = [0.94 0.96 1.0];
    ax.Title.FontSize = 12;
    xlabel(ax, 'Temps (min)');
    grid(ax, 'on');
    try
        disableDefaultInteractivity(ax);
        ax.Toolbar.Visible = 'off';
    catch
    end
end

function p = assembler_payload(pc_ts, t_min, cpu, puiss, temp, vent, net_in, net_out, ...
        disk, disk_ref, swap, ssh, son_db, son_ts, son_src, mahal, seuil_m, cyber, ...
        rul_th, rul_bas, rul_haut, rul_st, rul_me, rul_gl, comp_c, pente, ...
        sante, etat_code, etat_txt, cause, scenario, data_mode, son_mode, ...
        serveur_connecte, mes_ts, t_label, details)
    p = struct( ...
        'id', int32(1), ...
        'updated_at', iso_utc_now(), ...
        'pc_timestamp', pc_ts, ...
        't_sim_min', t_min, ...
        'cpu_ghz', cpu, ...
        'puissance_w', puiss, ...
        'temp_c', temp, ...
        'vent_pct', vent, ...
        'net_mbps', net_in, ...
        'net_out_mbps', net_out, ...
        'disk_go', disk, ...
        'ram_swap_mo', swap, ...
        'ssh_echec_min', ssh, ...
        'son_db', son_db, ...
        'son_temps_s', son_ts, ...
        'son_source', son_src, ...
        'score_mahal', mahal, ...
        'seuil_mahal', seuil_m, ...
        'score_cyber', cyber, ...
        'rul_thermique_min', rul_th, ...
        'rul_bas', rul_bas, ...
        'rul_haut', rul_haut, ...
        'rul_stockage_min', rul_st, ...
        'rul_memoire_min', rul_me, ...
        'rul_globale_min', rul_gl, ...
        'composant_critique', comp_c, ...
        'pente_temp', pente, ...
        'indice_sante', sante, ...
        'etat_code', etat_code, ...
        'etat_texte', etat_txt, ...
        'cause_probable', cause, ...
        'scenario', scenario, ...
        'data_mode', data_mode, ...
        'son_mode', son_mode, ...
        'serveur_connecte', serveur_connecte, ...
        'mesure_timestamp', mes_ts, ...
        'temps_relatif_label', t_label, ...
        'disk_ref_go', disk_ref, ...
        'details_materiel', details);
    p = normaliser_payload_etat_courant(p);
end

function p = construire_payload_deconnecte(data_mode, son_mode, scenario, msg)
    p = assembler_payload( ...
        char(datetime('now', 'Format', 'uuuu-MM-dd HH:mm:ss')), ...
        0, NaN, NaN, NaN, NaN, NaN, NaN, NaN, 397, NaN, NaN, ...
        NaN, NaN, 'Indisponible', NaN, NaN, NaN, ...
        -1, -1, -1, -1, -1, -1, 'Aucun', 0, ...
        NaN, -1, 'Serveur deconnecte', msg, scenario, ...
        data_mode, son_mode, false, NaN, 'Hors ligne', struct());
end

function p = normaliser_payload_etat_courant(p_in)
% Normalise strictement vers les 39 colonnes exactes de public.etat_courant_cri.
    p = struct();
    p.id                  = int32(1);
    p.updated_at          = iso_utc_now();
    p.pc_timestamp        = sanitiser_champ_texte(champ_gen(p_in, 'pc_timestamp', NaN), char(datetime('now', 'Format', 'uuuu-MM-dd HH:mm:ss')));
    p.t_sim_min           = sanitiser_champ_num(champ_gen(p_in, 't_sim_min', NaN), 2);
    p.cpu_ghz             = sanitiser_champ_num(champ_gen(p_in, 'cpu_ghz', NaN), 2);
    p.puissance_w         = sanitiser_champ_num(champ_gen(p_in, 'puissance_w', NaN), 1);
    p.temp_c              = sanitiser_champ_num(champ_gen(p_in, 'temp_c', NaN), 1);
    p.vent_pct            = sanitiser_champ_num(champ_gen(p_in, 'vent_pct', NaN), 1);
    p.net_mbps            = sanitiser_champ_num(champ_gen(p_in, 'net_mbps', NaN), 2);
    p.net_out_mbps        = sanitiser_champ_num(champ_gen(p_in, 'net_out_mbps', NaN), 2);
    p.disk_go             = sanitiser_champ_num(champ_gen(p_in, 'disk_go', NaN), 1);
    p.ram_swap_mo         = sanitiser_champ_num(champ_gen(p_in, 'ram_swap_mo', NaN), 1);
    p.ssh_echec_min       = sanitiser_champ_num(champ_gen(p_in, 'ssh_echec_min', NaN), 1);
    p.son_db              = sanitiser_champ_num(champ_gen(p_in, 'son_db', NaN), 1);
    p.son_temps_s         = sanitiser_champ_entier64(champ_gen(p_in, 'son_temps_s', NaN));
    p.son_source          = sanitiser_champ_texte(champ_gen(p_in, 'son_source', NaN), NaN);
    p.score_mahal         = sanitiser_champ_num(champ_gen(p_in, 'score_mahal', NaN), 2);
    p.seuil_mahal         = sanitiser_champ_num(champ_gen(p_in, 'seuil_mahal', NaN), 2);
    p.score_cyber         = sanitiser_champ_num(champ_gen(p_in, 'score_cyber', NaN), 2);
    p.rul_thermique_min   = sanitiser_champ_rul(champ_gen(p_in, 'rul_thermique_min', -1));
    p.rul_bas             = sanitiser_champ_rul(champ_gen(p_in, 'rul_bas', -1));
    p.rul_haut            = sanitiser_champ_rul(champ_gen(p_in, 'rul_haut', -1));
    p.rul_stockage_min    = sanitiser_champ_rul(champ_gen(p_in, 'rul_stockage_min', -1));
    p.rul_memoire_min     = sanitiser_champ_rul(champ_gen(p_in, 'rul_memoire_min', -1));
    p.rul_globale_min     = sanitiser_champ_rul(champ_gen(p_in, 'rul_globale_min', -1));
    p.composant_critique  = sanitiser_champ_texte(champ_gen(p_in, 'composant_critique', NaN), NaN);
    p.pente_temp          = sanitiser_champ_num(champ_gen(p_in, 'pente_temp', NaN), 3);
    p.indice_sante        = sanitiser_champ_entier32(champ_gen(p_in, 'indice_sante', NaN));
    p.etat_code           = sanitiser_champ_entier32(champ_gen(p_in, 'etat_code', NaN));
    p.etat_texte          = sanitiser_champ_texte(champ_gen(p_in, 'etat_texte', NaN), NaN);
    p.cause_probable      = sanitiser_champ_texte(champ_gen(p_in, 'cause_probable', NaN), NaN);
    p.scenario            = sanitiser_champ_texte(champ_gen(p_in, 'scenario', 'normal'), 'normal');
    p.data_mode           = sanitiser_champ_texte(champ_gen(p_in, 'data_mode', 'rejeu_reel'), 'rejeu_reel');
    p.son_mode            = sanitiser_champ_texte(champ_gen(p_in, 'son_mode', 'archive'), 'archive');
    p.serveur_connecte    = sanitiser_champ_bool(champ_gen(p_in, 'serveur_connecte', true), true);
    p.mesure_timestamp    = sanitiser_champ_texte(champ_gen(p_in, 'mesure_timestamp', NaN), NaN);
    p.temps_relatif_label = sanitiser_champ_texte(champ_gen(p_in, 'temps_relatif_label', NaN), NaN);
    p.disk_ref_go         = sanitiser_champ_num(champ_gen(p_in, 'disk_ref_go', 397), 1);
    if isnumeric(p.disk_ref_go) && isnan(p.disk_ref_go)
        p.disk_ref_go = 397;
    end
    p.details_materiel    = sanitiser_struct_json(champ_gen(p_in, 'details_materiel', struct()));
end

function [ok_main, err_msg] = synchroniser_supabase_hybride(url, key, p_live, envoyer_histo)
    persistent dernier_msg dernier_tic_w colonnes_absentes
    if isempty(dernier_msg), dernier_msg = ''; end
    if isempty(colonnes_absentes), colonnes_absentes = {}; end
    p_norm = normaliser_payload_etat_courant(p_live);
    url_etat = [char(url) '/rest/v1/etat_courant_cri?on_conflict=id'];
    [ok_main, code_main, body_main] = envoyer_json_supabase( ...
        'POST', url_etat, key, p_norm, 'resolution=merge-duplicates,return=minimal', 6);
    if ok_main
        err_msg = '';
        dernier_msg = '';
    else
        err_msg = sprintf('etat_courant_cri HTTP %d : %s', code_main, body_main);
        % Un seul warning par message distinct (ou toutes les 30 s) pour ne pas saturer la console
        if ~strcmp(err_msg, dernier_msg) || isempty(dernier_tic_w) || toc(dernier_tic_w) > 30
            warning('DashboardServeurCRI:SupabaseSync', '%s', err_msg);
            dernier_msg = err_msg;
            dernier_tic_w = tic;
        end
    end

    % Insertion historique isolee : ne fait jamais echouer etat_courant_cri
    if envoyer_histo && ok_main
        p_histo = rmfield(p_norm, {'id', 'updated_at'});
        for c_i = 1:numel(colonnes_absentes)
            if isfield(p_histo, colonnes_absentes{c_i})
                p_histo = rmfield(p_histo, colonnes_absentes{c_i});
            end
        end
        url_histo = [char(url) '/rest/v1/surveillance_serveur_cri'];
        n_avant = numel(colonnes_absentes);
        % Auto-reparation : si la table n'a pas une colonne (PGRST204), on l'ecarte et on reessaie
        for essai = 1:10
            [ok_h, code_h, body_h] = envoyer_json_supabase( ...
                'POST', url_histo, key, p_histo, 'return=minimal', 6);
            tok = regexp(body_h, 'Could not find the ''(\w+)'' column', 'tokens', 'once');
            if ok_h || isempty(tok) || ~isfield(p_histo, tok{1})
                break;
            end
            colonnes_absentes{end+1} = tok{1}; %#ok<AGROW>
            p_histo = rmfield(p_histo, tok{1});
        end
        if numel(colonnes_absentes) > n_avant
            warning('DashboardServeurCRI:ColonnesAbsentes', '%s', ...
                ['surveillance_serveur_cri : colonnes absentes ignorees (' strjoin(colonnes_absentes, ', ') ...
                 '). Executez supabase_setup.sql pour les ajouter.']);
        end
        if ~ok_h
            msg_h = sprintf('surveillance_serveur_cri HTTP %d : %s', code_h, body_h);
            warning('DashboardServeurCRI:SupabaseHisto', '%s', msg_h);
        end
    end
end

function [ok, status_code, err_body] = envoyer_json_supabase(method, url, key, payload, prefer_header, connect_timeout_s)
    ok = false;
    status_code = 0;
    err_body = '';
    json_str = '';
    try
        json_str   = strtrim(char(jsonencode(payload)));
        json_bytes = unicode2native(json_str, 'UTF-8');
        headers = [ ...
            matlab.net.http.HeaderField('apikey', char(key)), ...
            matlab.net.http.HeaderField('Authorization', ['Bearer ' char(key)]), ...
            matlab.net.http.HeaderField('Content-Type', 'application/json; charset=utf-8'), ...
            matlab.net.http.HeaderField('Prefer', char(prefer_header))];
        % CORRECTIF PGRST102 : assigner Payload (octets bruts), JAMAIS MessageBody(json_bytes),
        % sinon MATLAB re-encode le vecteur uint8 en tableau JSON [123,34,105,100,...].
        body = matlab.net.http.MessageBody();
        body.Payload = json_bytes(:)';
        req = matlab.net.http.RequestMessage(upper(char(method)), headers, body);
        httpOpts = matlab.net.http.HTTPOptions('ConnectTimeout', connect_timeout_s);
        resp = req.send(matlab.net.URI(char(url)), httpOpts);
        status_code = double(resp.StatusCode);
        if status_code >= 200 && status_code < 300
            ok = true;
        else
            preview = json_str(1:min(160, numel(json_str)));
            err_body = sprintf('%s | Payload debut: %s', extraire_texte_erreur_http(resp), preview);
        end
    catch ME
        err_body = ME.message;
    end
end

function txt = extraire_texte_erreur_http(resp)
    txt = '';
    try
        if ~isempty(resp.Body) && ~isempty(resp.Body.Data)
            d = resp.Body.Data;
            if isstruct(d)
                txt = char(jsonencode(d));
            elseif isa(d, 'uint8')
                txt = native2unicode(d(:)', 'UTF-8');
            else
                txt = char(string(d));
            end
        end
    catch
    end
    if isempty(strtrim(txt))
        try
            txt = char(string(resp.StatusLine.ReasonPhrase));
        catch
            txt = 'Reponse HTTP vide';
        end
    end
end

function [fifo, last_id, son_lisse, derniere_val, derniere_heure, derniere_tic] = ...
        charger_paquet_esp32_fifo(url, key, fifo, last_id, son_lisse, derniere_val, derniere_heure, derniere_tic)
    try
        opts = weboptions('Timeout', 8, 'HeaderFields', { ...
            'apikey', char(key); 'Authorization', ['Bearer ' char(key)]});
        if last_id > 0
            u = sprintf('%s/rest/v1/mesures_son_cri?select=id,date,heure,son_db&id=gt.%d&order=id.asc&limit=50', ...
                char(url), round(last_id));
        else
            u = sprintf('%s/rest/v1/mesures_son_cri?select=id,date,heure,son_db&order=id.desc&limit=20', ...
                char(url));
        end
        d = webread(u, opts);
        if isstruct(d) && ~isempty(d)
            if last_id == 0
                d = flipud(d(:));
            end
            for i = 1:numel(d)
                id_i = champ_num(d(i), 'id', 0);
                db_i = champ_num(d(i), 'son_db', NaN);
                if ~isfinite(db_i)
                    continue;
                end
                h_i = sanitiser_champ_texte(champ_gen(d(i), 'heure', '--:--:--'), '--:--:--');
                last_id = max(last_id, id_i);
                entry = struct('son_db', db_i, 'heure', h_i, 'dt_utc', datetime('now', 'TimeZone', 'UTC'));
                fifo(end+1) = entry; %#ok<AGROW>
                if numel(fifo) > 120
                    fifo = fifo(end-119:end);
                end
                if isfinite(son_lisse)
                    son_lisse = 0.25 * db_i + 0.75 * son_lisse;
                else
                    son_lisse = db_i;
                end
                derniere_val   = db_i;
                derniere_heure = h_i;
                derniere_tic   = tic;
            end
        end
    catch
    end
end

function [live, ok, dt_live] = lire_serveur_live(url, key)
    live = struct();
    ok = false;
    dt_live = NaT;
    try
        opts = weboptions('Timeout', 8, 'HeaderFields', { ...
            'apikey', char(key); 'Authorization', ['Bearer ' char(key)]});
        try
            d = webread([char(url) '/rest/v1/mesures_serveur_live_cri?select=*&order=created_at.desc&limit=1'], opts);
        catch
            d = webread([char(url) '/rest/v1/mesures_serveur_live_cri?select=*&order=cree_le.desc&limit=1'], opts);
        end
        if isstruct(d) && ~isempty(d)
            r = d(1);
            raw_ts = '';
            if isfield(r, 'created_at') && ~isempty(r.created_at)
                raw_ts = char(string(r.created_at));
            elseif isfield(r, 'cree_le') && ~isempty(r.cree_le)
                raw_ts = char(string(r.cree_le));
            end
            dt_utc = parser_timestamp_utc(raw_ts);
            if isnat(dt_utc)
                return;
            end
            if abs(seconds(datetime('now', 'TimeZone', 'UTC') - dt_utc)) > 120
                return;
            end
            dt_utc.TimeZone = '';
            dt_live = dt_utc;
            live = r;
            ok = true;
        end
    catch
    end
end

function [cmd, ok] = lire_commande_web(url, key)
    cmd = struct();
    ok = false;
    try
        opts = weboptions('Timeout', 6, 'HeaderFields', { ...
            'apikey', char(key); 'Authorization', ['Bearer ' char(key)]});
        d = webread([char(url) '/rest/v1/commande_serveur_cri?select=*&order=updated_at.desc&limit=1'], opts);
        if isstruct(d) && ~isempty(d)
            cmd = d(1);
            ok = true;
        end
    catch
    end
end

function ecrire_commande_web(url, key, data_mode, son_mode, scenario)
    payload = struct( ...
        'id', int32(1), ...
        'data_mode', char(data_mode), ...
        'scenario', char(scenario), ...
        'esp32_live', logical(strcmp(son_mode, 'live')), ...
        'updated_at', iso_utc_now());
    [ok, code, body] = envoyer_json_supabase( ...
        'POST', [char(url) '/rest/v1/commande_serveur_cri?on_conflict=id'], ...
        key, payload, 'resolution=merge-duplicates,return=minimal', 10);
    if ~ok
        msg_c = sprintf('commande_serveur_cri HTTP %d : %s', code, body);
        if code == 404
            msg_c = [msg_c ' -> table absente : executez supabase_setup.sql dans Supabase.'];
        end
        warning('DashboardServeurCRI:SupabaseCmd', '%s', msg_c);
    end
end

function ts = iso_utc_now()
    ts = char(datetime('now', 'TimeZone', 'UTC', 'Format', 'uuuu-MM-dd''T''HH:mm:ss''Z'''));
end

function dt_utc = parser_timestamp_utc(raw_ts)
    dt_utc = NaT('TimeZone', 'UTC');
    s = strtrim(char(string(raw_ts)));
    if isempty(s)
        return;
    end
    tok = regexp(s, '^(\d{4}-\d{2}-\d{2})[T ](\d{2}:\d{2}:\d{2})(?:\.\d+)?(Z|[+-]\d{2}(?::?\d{2})?)?$', 'tokens', 'once');
    if isempty(tok)
        return;
    end
    dt_utc = datetime([tok{1} 'T' tok{2}], 'InputFormat', 'uuuu-MM-dd''T''HH:mm:ss', 'TimeZone', 'UTC');
    tz = tok{3};
    if ~isempty(tz) && ~strcmpi(tz, 'Z')
        sgn = 1;
        if tz(1) == '-'
            sgn = -1;
        end
        tz_digits = regexprep(tz(2:end), ':', '');
        hh = str2double(tz_digits(1:2));
        mm = 0;
        if numel(tz_digits) >= 4
            mm = str2double(tz_digits(3:4));
        end
        dt_utc = dt_utc - sgn * (hours(hh) + minutes(mm));
    end
end

function v = sanitiser_champ_num(val, dec)
    if isempty(val) || iscell(val) || islogical(val)
        v = NaN;
        return;
    end
    if ischar(val) || isstring(val)
        if isstring(val) && ismissing(val(1))
            v = NaN;
            return;
        end
        x = str2double(strrep(char(string(val(1))), ',', '.'));
    elseif isnumeric(val)
        x = double(val(1));
    else
        v = NaN;
        return;
    end
    if ~isfinite(x)
        v = NaN;
    else
        v = round(x, dec);
    end
end

function v = sanitiser_champ_rul(val)
    x = sanitiser_champ_num(val, 1);
    if isnan(x)
        v = -1;
    else
        v = x;
    end
end

function v = sanitiser_champ_entier32(val)
    x = sanitiser_champ_num(val, 0);
    if isnan(x)
        v = NaN;
    else
        v = int32(x);
    end
end

function v = sanitiser_champ_entier64(val)
    x = sanitiser_champ_num(val, 0);
    if isnan(x)
        v = NaN;
    else
        v = int64(x);
    end
end

function v = sanitiser_champ_texte(val, defaut)
    if isempty(val)
        v = defaut;
        return;
    end
    if iscell(val)
        val = val{1};
        if isempty(val)
            v = defaut;
            return;
        end
    end
    if isnumeric(val) && all(isnan(val))
        v = defaut;
        return;
    end
    if isstring(val)
        if ismissing(val(1))
            v = defaut;
            return;
        end
        s = strtrim(char(val(1)));
        if isempty(s), v = defaut; else, v = s; end
        return;
    end
    try
        s = strtrim(char(string(val)));
        if isempty(s)
            v = defaut;
        else
            v = s;
        end
    catch
        v = defaut;
    end
end

function v = sanitiser_champ_bool(val, defaut)
    if isempty(val)
        v = logical(defaut);
    elseif islogical(val)
        v = logical(val(1));
    elseif isnumeric(val) && isfinite(val(1))
        v = logical(val(1) ~= 0);
    else
        v = logical(defaut);
    end
end

function s_out = sanitiser_struct_json(s_in)
    s_out = struct();
    if ~isstruct(s_in) || isempty(s_in)
        return;
    end
    s_in = s_in(1);
    flds = fieldnames(s_in);
    for i = 1:numel(flds)
        fn = flds{i};
        v = s_in.(fn);
        if isnumeric(v)
            if isempty(v)
                s_out.(fn) = NaN;
            elseif isscalar(v)
                dv = double(v);
                if ~isfinite(dv)
                    s_out.(fn) = NaN;
                else
                    s_out.(fn) = dv;
                end
            else
                dv = double(v);
                dv(~isfinite(dv)) = NaN;
                s_out.(fn) = dv;
            end
        elseif islogical(v)
            s_out.(fn) = logical(v(1));
        elseif isstruct(v)
            s_out.(fn) = sanitiser_struct_json(v);
        elseif ischar(v)
            s_out.(fn) = strtrim(v);
        elseif isstring(v)
            if ismissing(v(1))
                s_out.(fn) = NaN;
            else
                s_out.(fn) = strtrim(char(v(1)));
            end
        else
            s_out.(fn) = NaN;
        end
    end
end

function val = champ_gen(s, nom, defaut)
    if isstruct(s) && ~isempty(s) && isfield(s(1), nom)
        tmp = s(1).(nom);
        if ~isempty(tmp)
            val = tmp;
            return;
        end
    end
    val = defaut;
end

function val = champ_num(s, nom, defaut)
    raw = champ_gen(s, nom, defaut);
    val = sanitiser_champ_num(raw, 6);
    if isnan(val)
        val = defaut;
    end
end

function s = extraire_chassis_k(chassis, k)
    s = struct();
    if ~isstruct(chassis) || isempty(chassis)
        return;
    end
    flds = fieldnames(chassis);
    for i = 1:numel(flds)
        fn = flds{i};
        vec = chassis.(fn);
        if isnumeric(vec) && numel(vec) >= k
            val = double(vec(k));
            if isfinite(val)
                s.(fn) = round(val, 2);
            else
                s.(fn) = NaN;
            end
        end
    end
end

function lbl = formater_temps_relatif(dt)
    if isnat(dt)
        lbl = '--';
        return;
    end
    maint = datetime('now');
    d_sec = seconds(maint - dt);
    if d_sec < 60 && d_sec >= -5
        lbl = 'A l''instant';
    elseif dateshift(dt, 'start', 'day') == dateshift(maint, 'start', 'day')
        lbl = ['Aujourd''hui ' char(dt, 'HH:mm:ss')];
    else
        lbl = char(dt, 'dd/MM/uuuu HH:mm:ss');
    end
end

function r = ternaire(cond, a, b)
    if cond
        r = a;
    else
        r = b;
    end
end