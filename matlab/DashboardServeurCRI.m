function DashboardServeurCRI()
% DASHBOARDSERVEURCRI
% Interface principale du projet "Un serveur sous surveillance : detecter les
% anomalies et prevoir la panne du serveur du CRI a partir de ses signaux".
% Inclut la file FIFO sans doublon pour l'ESP32, la separation UPSERT 1s /
% historique 5s, l'alerte Webhook, le benchmark des modeles et le lien soutenance.

    SUPA_URL = 'https://dpmtkovjdzoptvsruzpn.supabase.co';
    SUPA_KEY = 'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6ImRwbXRrb3ZqZHpvcHR2c3J1enBuIiwicm9sZSI6ImFub24iLCJpYXQiOjE3OTcyNjc1OTMsImV4cCI6MjExMjg0MzU5M30.mNd6N7ygFXY4ZiUgVY2NF38yBe8pI0pIAsjbuCduwG8';

    S.res = analyser_serveur_cri('mesures-avancees-serveur-20261210-2233.csv', 'normal', true);
    S.idx = 30;
    S.tick_count = 0;
    S.en_cours = true;
    S.esp32_live = true;
    S.export_web = true;
    S.webhook_url = '';
    S.url_vercel = 'https://serveur-cri-surveillance.vercel.app';
    S.dernier_webhook_tic = uint64(0);

    % File FIFO pour eviter toute lecture en double des paquets ESP32 (48, 50, 52, 54...)
    S.esp32_file = struct('cle', {}, 'son_db', {}, 'heure', {}, 'temps_s', {});
    S.esp32_derniere_cle = "";
    S.esp32_derniere_val = S.res.son_moy(30);
    S.esp32_derniere_heure = "--:--:--";
    S.esp32_dernier_temps_s = 0;

    S.hist_brut_alerte = false(numel(S.res.t), 1);
    S.logs = {};

    % Palette sombre
    C_BG      = [0.043 0.067 0.125];
    C_CARD    = [0.067 0.094 0.153];
    C_HEADER  = [0.031 0.047 0.090];
    C_TEXT    = [0.945 0.961 0.976];
    C_MUTED   = [0.580 0.639 0.722];
    C_CYAN    = [0.220 0.741 0.973];
    C_EMERALD = [0.063 0.725 0.506];
    C_AMBER   = [0.961 0.620 0.043];
    C_ROSE    = [0.957 0.247 0.369];
    C_VIOLET  = [0.655 0.545 0.980];

    fig = uifigure('Name', 'Un serveur sous surveillance | Supervision Predictive & Cybersecurite - CRI', ...
                   'Position', [30, 30, 1400, 840], 'Color', C_BG);

    gl = uigridlayout(fig, [3, 1]);
    gl.RowHeight = {72, 38, '1x'};
    gl.Padding = [12 12 12 12];
    gl.RowSpacing = 8;
    gl.BackgroundColor = C_BG;

    %% Bandeau superieur de pilotage
    topPanel = uipanel(gl, 'BackgroundColor', C_HEADER, 'BorderType', 'line');
    topGrid = uigridlayout(topPanel, [1, 10]);
    topGrid.ColumnWidth = {245, 78, 78, 88, 225, 135, 135, 115, 24, '1x'};
    topGrid.Padding = [10 12 10 12];
    topGrid.BackgroundColor = C_HEADER;

    uilabel(topGrid, 'Text', 'SERVEUR CRI // SURVEILLANCE', ...
        'FontSize', 15, 'FontWeight', 'bold', 'FontColor', C_CYAN);

    btnPlay = uibutton(topGrid, 'Text', 'Pause', 'FontWeight', 'bold', ...
        'BackgroundColor', [0.08 0.45 0.32], 'FontColor', 'white');

    btnReset = uibutton(topGrid, 'Text', 'Rejouer', 'FontWeight', 'bold', ...
        'BackgroundColor', [0.18 0.24 0.34], 'FontColor', C_TEXT);

    ddVitesse = uidropdown(topGrid, ...
        'Items', {'1x (1 s)', '2x (0.5 s)', '5x (0.2 s)'}, ...
        'ItemsData', {1.0, 0.5, 0.2}, 'Value', 1.0, ...
        'BackgroundColor', C_CARD, 'FontColor', C_TEXT);

    ddScenario = uidropdown(topGrid, ...
        'Items', {'Normal (Donnees reelles CSV)', 'Panne : Derive thermique', ...
                  'Panne : Usure ventilateur (son)', 'Panne : Saturation stockage', ...
                  'Cyber : Minage CPU cache', 'Cyber : Saturation DDoS', ...
                  'Cyber : Force brute SSH'}, ...
        'ItemsData', {'normal', 'panne_thermique', 'usure_ventilateur', 'saturation_stockage', ...
                      'cyber_minage', 'cyber_ddos', 'cyber_bruteforce'}, ...
        'Value', 'normal', 'FontWeight', 'bold', ...
        'BackgroundColor', C_CARD, 'FontColor', C_TEXT);

    btnEsp32 = uibutton(topGrid, 'Text', 'ESP32 Live : ON', 'FontWeight', 'bold', ...
        'BackgroundColor', [0.35 0.22 0.65], 'FontColor', 'white');

    btnWeb = uibutton(topGrid, 'Text', 'Cloud Web : ON', 'FontWeight', 'bold', ...
        'BackgroundColor', [0.08 0.42 0.62], 'FontColor', 'white');

    btnConfig = uibutton(topGrid, 'Text', 'Webhook / Web', 'FontWeight', 'bold', ...
        'BackgroundColor', [0.22 0.28 0.38], 'FontColor', C_TEXT);

    lampEtat = uilamp(topGrid, 'Color', C_EMERALD);

    lblStatut = uilabel(topGrid, 'Text', 'NORMAL | Cloud OK', ...
        'FontSize', 11, 'FontWeight', 'bold', 'FontColor', C_EMERALD, ...
        'HorizontalAlignment', 'right');

    %% Bandeau de diagnostic
    diagPanel = uipanel(gl, 'BackgroundColor', C_CARD, 'BorderType', 'line');
    diagGrid = uigridlayout(diagPanel, [1, 2]);
    diagGrid.ColumnWidth = {195, '1x'};
    diagGrid.Padding = [12 4 12 4];
    diagGrid.BackgroundColor = C_CARD;

    uilabel(diagGrid, 'Text', 'DIAGNOSTIC SYSTEME :', ...
        'FontSize', 11, 'FontWeight', 'bold', 'FontColor', C_CYAN);
    lblDiagnostic = uilabel(diagGrid, 'Text', 'Initialisation de la surveillance multivariee...', ...
        'FontSize', 12, 'FontWeight', 'bold', 'FontColor', C_TEXT);

    %% Systeme a 5 onglets
    tg = uitabgroup(gl);

    % Onglet 1 : Supervision Hybride
    tab1 = uitab(tg, 'Title', '  1. Supervision Hybride  ', 'BackgroundColor', C_BG);
    g1 = uigridlayout(tab1, [3, 5]);
    g1.RowHeight = {84, '1x', '1x'};
    g1.Padding = [10 10 10 10]; g1.RowSpacing = 10; g1.ColumnSpacing = 10;
    g1.BackgroundColor = C_BG;

    kpiPuiss = creer_kpi(g1, 1, 1, 'PUISSANCE [CSV]', '86.4 W', C_CYAN, C_CARD, C_MUTED);
    kpiTemp  = creer_kpi(g1, 1, 2, 'TEMP. STOCKAGE [CSV]', '44.0 C', C_AMBER, C_CARD, C_MUTED);
    kpiSon   = creer_kpi(g1, 1, 3, 'MICRO ESP32 [FIFO LIVE]', '42.5 dB', C_VIOLET, C_CARD, C_MUTED);
    kpiSante = creer_kpi(g1, 1, 4, 'INDICE DE SANTE', '98 %', C_EMERALD, C_CARD, C_MUTED);
    kpiRul   = creer_kpi(g1, 1, 5, 'RUL GLOBALE MIN.', 'Stable (> 24 h)', C_EMERALD, C_CARD, C_MUTED);

    axLive1 = creer_axe(g1, 2, [1 3], 'Serveur [Rejeu CSV] : Charge CPU (GHz) & Puissance (W)', C_CARD, C_TEXT, C_MUTED);
    axLive2 = creer_axe(g1, 2, [4 5], 'Hybride : Temp. Serveur [CSV] & Bruit Micro [ESP32 Live]', C_CARD, C_TEXT, C_MUTED);
    axMahal = creer_axe(g1, 3, [1 5], 'Distance de Mahalanobis Multivariee (7 Canaux : 6 Serveur + 1 Micro ESP32)', C_CARD, C_TEXT, C_MUTED);

    % Onglet 2 : Acoustique & Mecanique
    tab2 = uitab(tg, 'Title', '  2. Acoustique & Mecanique  ', 'BackgroundColor', C_BG);
    g2 = uigridlayout(tab2, [1, 2]);
    g2.Padding = [10 10 10 10]; g2.ColumnSpacing = 10; g2.BackgroundColor = C_BG;

    axLissage = creer_axe(g2, 1, 1, 'Bruit ESP32 (Echantillons distincts) : Brut vs EWMA', C_CARD, C_TEXT, C_MUTED);
    axCorr    = creer_axe(g2, 1, 2, 'Signature Mecanique : Ventilateur [CSV] vs Bruit [ESP32]', C_CARD, C_TEXT, C_MUTED);

    % Onglet 3 : Prevision Multi-Composants (RUL)
    tab3 = uitab(tg, 'Title', '  3. Prevision Multi-Composants (RUL)  ', 'BackgroundColor', C_BG);
    g3 = uigridlayout(tab3, [1, 3]);
    g3.ColumnWidth = {320, '1x', '1x'};
    g3.Padding = [10 10 10 10]; g3.ColumnSpacing = 10; g3.BackgroundColor = C_BG;

    pGauge = uipanel(g3, 'Title', 'Sante & RUL par Composant', 'FontWeight', 'bold', ...
        'BackgroundColor', C_CARD, 'ForegroundColor', C_TEXT);
    gGauge = uigridlayout(pGauge, [5, 1]);
    gGauge.RowHeight = {'1x', 36, 32, 32, 65};
    gGauge.BackgroundColor = C_CARD;

    gaugeSante = uigauge(gGauge, 'circular', 'Limits', [0 100], 'Value', 98, ...
        'BackgroundColor', C_CARD, 'FontColor', C_TEXT);
    gaugeSante.ScaleColors = {C_ROSE, C_AMBER, C_EMERALD};
    gaugeSante.ScaleColorLimits = [0 40; 40 75; 75 100];

    lblRulTh = uilabel(gGauge, 'Text', 'RUL Thermique (65 C) : Stable', ...
        'FontSize', 13, 'FontWeight', 'bold', 'FontColor', C_EMERALD, 'HorizontalAlignment', 'center');
    lblRulDk = uilabel(gGauge, 'Text', 'RUL Stockage (431 Go) : Stable', ...
        'FontSize', 13, 'FontWeight', 'bold', 'FontColor', C_CYAN, 'HorizontalAlignment', 'center');
    lblRulRm = uilabel(gGauge, 'Text', 'RUL Memoire Swap : Stable', ...
        'FontSize', 13, 'FontWeight', 'bold', 'FontColor', C_VIOLET, 'HorizontalAlignment', 'center');
    lblAction = uilabel(gGauge, 'Text', 'Aucune intervention requise.', ...
        'WordWrap', 'on', 'HorizontalAlignment', 'center', 'FontSize', 11, 'FontColor', C_MUTED);

    axRulProj = creer_axe(g3, 1, [2 3], 'Projection Thermique & Intervalle de Confiance avant Seuil (65 C)', C_CARD, C_TEXT, C_MUTED);

    % Onglet 4 : Cybersecurite & Journal
    tab4 = uitab(tg, 'Title', '  4. Cybersecurite & Journal  ', 'BackgroundColor', C_BG);
    g4 = uigridlayout(tab4, [2, 2]);
    g4.RowHeight = {'1x', 44};
    g4.Padding = [10 10 10 10]; g4.RowSpacing = 10; g4.ColumnSpacing = 10; g4.BackgroundColor = C_BG;

    axCyber = creer_axe(g4, 1, 1, 'Analyse Comportementale : CPU (GHz) vs Reseau Entrant (Mbit/s)', C_CARD, C_TEXT, C_MUTED);

    tblLogs = uitable(g4, 'ColumnName', {'Heure', 'Categorie', 'Diagnostic', 'Gravite'}, ...
        'ColumnWidth', {80, 110, 'auto', 85}, ...
        'BackgroundColor', [C_CARD; 0.09 0.125 0.20], 'ForegroundColor', C_TEXT);
    tblLogs.Layout.Row = 1; tblLogs.Layout.Column = 2;

    btnExport = uibutton(g4, 'Text', 'Exporter le journal des incidents (CSV)', ...
        'FontWeight', 'bold', 'BackgroundColor', [0.12 0.38 0.58], 'FontColor', 'white');
    btnExport.Layout.Row = 2; btnExport.Layout.Column = 2;

    % Onglet 5 : Benchmark Comparatif des Modeles
    tab5 = uitab(tg, 'Title', '  5. Benchmark Modeles  ', 'BackgroundColor', C_BG);
    g5 = uigridlayout(tab5, [2, 1]);
    g5.RowHeight = {180, '1x'};
    g5.Padding = [10 10 10 10]; g5.RowSpacing = 10; g5.BackgroundColor = C_BG;

    tblBench = uitable(g5, 'BackgroundColor', [C_CARD; 0.09 0.125 0.20], 'ForegroundColor', C_TEXT);
    axBench  = creer_axe(g5, 2, 1, 'Comparaison des Performances : Temps d''Avance avant Panne (min) & Score AUC', C_CARD, C_TEXT, C_MUTED);

    % Execution initiale du benchmark et publication vers Supabase
    T_bench = benchmark_modeles_cri(true);
    tblBench.Data = T_bench;
    bar(axBench, categorical(T_bench.Modeles), T_bench.Avance_min, 0.45, 'FaceColor', C_CYAN);
    ylabel(axBench, 'Avance detection avant seuil critique (min)');

    %% Timer temps reel
    tmr = timer('ExecutionMode', 'fixedSpacing', 'Period', 1.0, ...
                'TimerFcn', @(~,~) pas_supervision());

    btnPlay.ButtonPushedFcn      = @(~,~) toggle_play();
    btnReset.ButtonPushedFcn     = @(~,~) reset_sim();
    ddVitesse.ValueChangedFcn  = @(~,~) changer_vitesse();
    ddScenario.ValueChangedFcn = @(~,~) changer_scenario();
    btnEsp32.ButtonPushedFcn     = @(~,~) toggle_esp32();
    btnWeb.ButtonPushedFcn       = @(~,~) toggle_web();
    btnConfig.ButtonPushedFcn    = @(~,~) ouvrir_config_soutenance();
    btnExport.ButtonPushedFcn    = @(~,~) exporter_logs();
    fig.CloseRequestFcn          = @(~,~) fermer_proprement();

    start(tmr);

    %% Fonctions internes
    function toggle_play()
        S.en_cours = ~S.en_cours;
        btnPlay.Text = ternaire(S.en_cours, 'Pause', 'Reprendre');
        btnPlay.BackgroundColor = ternaire(S.en_cours, [0.08 0.45 0.32], [0.75 0.45 0.08]);
    end

    function reset_sim()
        S.idx = 30; S.tick_count = 0; S.logs = {}; tblLogs.Data = {};
        S.hist_brut_alerte(:) = false;
        if ~S.en_cours, toggle_play(); end
    end

    function changer_vitesse()
        stop(tmr);
        tmr.Period = ddVitesse.Value;
        start(tmr);
    end

    function changer_scenario()
        sc = ddScenario.Value;
        S.res = analyser_serveur_cri('mesures-avancees-serveur-20261210-2233.csv', sc, false);
        S.logs = {}; tblLogs.Data = {};
        S.hist_brut_alerte(:) = false;
        S.idx = ternaire(strcmp(sc, 'normal'), 30, 145);
    end

    function toggle_esp32()
        S.esp32_live = ~S.esp32_live;
        btnEsp32.Text = ternaire(S.esp32_live, 'ESP32 Live : ON', 'ESP32 Live : OFF');
        btnEsp32.BackgroundColor = ternaire(S.esp32_live, [0.35 0.22 0.65], [0.22 0.27 0.35]);
    end

    function toggle_web()
        S.export_web = ~S.export_web;
        btnWeb.Text = ternaire(S.export_web, 'Cloud Web : ON', 'Cloud Web : OFF');
        btnWeb.BackgroundColor = ternaire(S.export_web, [0.08 0.42 0.62], [0.22 0.27 0.35]);
    end

    function ouvrir_config_soutenance()
        rep = inputdlg({ ...
            'URL du site Web Vercel (a partager au jury) :', ...
            'URL Webhook Discord / Telegram (optionnel, notifications critiques) :'}, ...
            'Configuration Soutenance & Alertes', [1 65], {S.url_vercel, S.webhook_url});
        if ~isempty(rep)
            S.url_vercel = strtrim(rep{1});
            S.webhook_url = strtrim(rep{2});
            try
                web(S.url_vercel, '-browser');
            catch
            end
        end
    end

    function pas_supervision()
        if ~isvalid(fig) || ~S.en_cours, return; end

        S.tick_count = S.tick_count + 1;
        k = S.idx;
        r = S.res;

        % 1. Lecture FIFO sans doublon de l'ESP32 (48 -> 50 -> 52 -> 54)
        src_son = 'Profil acoustique [CSV]';
        if S.esp32_live
            if isempty(S.esp32_file)
                [nouveaux, derniere_cle] = charger_paquet_esp32_fifo(SUPA_URL, SUPA_KEY, S.esp32_derniere_cle);
                if ~isempty(nouveaux)
                    S.esp32_file = [S.esp32_file, nouveaux];
                    S.esp32_derniere_cle = derniere_cle;
                end
            end

            if ~isempty(S.esp32_file)
                ech = S.esp32_file(1);
                S.esp32_file(1) = [];
                S.esp32_derniere_val = ech.son_db;
                S.esp32_derniere_heure = ech.heure;
                S.esp32_dernier_temps_s = ech.temps_s;
                src_son = sprintf('ESP32 Live (%s | t=%ds | file:%d)', ech.heure, ech.temps_s, numel(S.esp32_file));
            else
                src_son = sprintf('ESP32 Maintien (%s | attente +2s)', S.esp32_derniere_heure);
            end

            r.son_moy(k) = S.esp32_derniere_val;
            r.son_lisse(k) = 0.25 * S.esp32_derniere_val + 0.75 * r.son_lisse(max(1, k-1));
        end

        % 2. Recalcul Mahalanobis 7 canaux et persistance 3 fenetres
        x_now = [r.cpu(k), r.puiss(k), r.temp(k), r.vent(k), r.net_in(k), r.son_moy(k), r.ssh_echec(k)];
        z_now = (x_now - r.mu_ref) ./ r.sig_ref;
        r.score_mahal(k) = sqrt((z_now * r.inv_cov) * z_now');

        brut = (r.score_mahal(k) > r.seuil_mahal) || (r.score_cyber(k) > r.seuil_cyber) || ...
               (~isnan(r.rul_globale(k)) && r.rul_globale(k) < 30);
        S.hist_brut_alerte(k) = brut;

        if brut
            if k >= 3 && S.hist_brut_alerte(k-1) && S.hist_brut_alerte(k-2)
                r.etat_alerte(k) = 2;
            else
                r.etat_alerte(k) = 1;
            end
        else
            r.etat_alerte(k) = 0;
        end

        r.indice_sante(k) = max(0, min(100, round(100 * exp(-max(0, r.score_mahal(k) - 2.0) / 15.0))));
        r.causes(k) = diagnostiquer_cause_live(z_now, r.pente_C_min(k), r.rul_thermique(k), r.rul_stockage(k), r.etat_alerte(k));
        S.res = r;

        % 3. Separation Cloud : UPSERT etat_courant_cri (1s) + INSERT surveillance_serveur_cri (5s ou alerte)
        info_cloud = 'Web OFF';
        if S.export_web
            ecrire_histo = (mod(S.tick_count, 5) == 0) || (r.etat_alerte(k) >= 1);
            [ok_cloud, ms_cloud] = synchroniser_supabase_hybride(SUPA_URL, SUPA_KEY, r, k, src_son, S.esp32_dernier_temps_s, ecrire_histo);
            if ok_cloud
                tag_h = ternaire(ecrire_histo, 'UPSERT+HIST', 'UPSERT');
                info_cloud = sprintf('Web %s (%d ms)', tag_h, ms_cloud);
            else
                info_cloud = 'Web Hors Ligne';
            end
        end

        % 4. Webhook automatique si alerte critique confirmee (cooldown 30 s)
        if r.etat_alerte(k) == 2 && ~isempty(S.webhook_url) && toc(S.dernier_webhook_tic) > 30
            envoyer_webhook_alerte(S.webhook_url, r, k);
            S.dernier_webhook_tic = tic;
        end

        % 5. Mise a jour visuelle
        t_min = r.t(1:k) / 60.0;
        kpiPuiss.Text = sprintf('%.1f W', r.puiss(k));
        kpiTemp.Text  = sprintf('%.1f C', r.temp(k));
        kpiSon.Text   = sprintf('%.1f dB', r.son_moy(k));
        kpiSante.Text = sprintf('%d %%', r.indice_sante(k));
        gaugeSante.Value = r.indice_sante(k);
        lblDiagnostic.Text = char(r.causes(k));

        lblRulTh.Text = formater_rul('RUL Thermique (65 C)', r.rul_thermique(k));
        lblRulDk.Text = formater_rul('RUL Stockage (431 Go)', r.rul_stockage(k));
        lblRulRm.Text = formater_rul('RUL Memoire Swap', r.rul_memoire(k));

        if isnan(r.rul_globale(k))
            kpiRul.Text = 'Stable (> 24 h)';
            kpiRul.FontColor = C_EMERALD;
        else
            kpiRul.Text = sprintf('%.1f min (%s)', r.rul_globale(k), char(r.comp_critique(k)));
            kpiRul.FontColor = C_ROSE;
        end

        if r.etat_alerte(k) == 2
            lampEtat.Color = C_ROSE;
            lblStatut.Text = ['ALERTE CRITIQUE  |  ' info_cloud];
            lblStatut.FontColor = C_ROSE;
            lblAction.Text = 'Alerte confirmee (3 fenetres) : intervention requise.';
            ajouter_log(r, k);
        elseif r.etat_alerte(k) == 1
            lampEtat.Color = C_AMBER;
            lblStatut.Text = ['VIGILANCE  |  ' info_cloud];
            lblStatut.FontColor = C_AMBER;
            lblAction.Text = 'Depassement detecte : verification en cours...';
        else
            lampEtat.Color = C_EMERALD;
            lblStatut.Text = ['NORMAL  |  ' src_son '  |  ' info_cloud];
            lblStatut.FontColor = C_EMERALD;
            lblAction.Text = 'Aucune intervention requise.';
        end

        yyaxis(axLive1, 'left');
        plot(axLive1, t_min, r.cpu(1:k), 'Color', C_CYAN, 'LineWidth', 1.8);
        axLive1.YAxis(1).Color = C_CYAN; ylabel(axLive1, 'CPU [CSV] (GHz)');
        yyaxis(axLive1, 'right');
        plot(axLive1, t_min, r.puiss(1:k), 'Color', C_AMBER, 'LineWidth', 1.5);
        axLive1.YAxis(2).Color = C_AMBER; ylabel(axLive1, 'Puissance [CSV] (W)');
        xlabel(axLive1, 'Temps rejeu (min)');

        yyaxis(axLive2, 'left');
        plot(axLive2, t_min, r.temp(1:k), 'Color', C_AMBER, 'LineWidth', 1.8);
        yline(axLive2, r.TEMP_CRITIQUE, '--', 'Color', C_ROSE, 'LineWidth', 1.2);
        axLive2.YAxis(1).Color = C_AMBER; ylabel(axLive2, 'Temp. [CSV] (C)');
        yyaxis(axLive2, 'right');
        plot(axLive2, t_min, r.son_moy(1:k), 'Color', C_VIOLET, 'LineWidth', 1.8);
        axLive2.YAxis(2).Color = C_VIOLET; ylabel(axLive2, 'Bruit [ESP32] (dB)');
        xlabel(axLive2, 'Temps rejeu (min)');

        area(axMahal, t_min, r.score_mahal(1:k), 'FaceColor', C_CYAN, 'FaceAlpha', 0.18, 'EdgeColor', C_CYAN, 'LineWidth', 1.8);
        hold(axMahal, 'on');
        yline(axMahal, r.seuil_mahal, '--', sprintf('Seuil Alarme (%.2f)', r.seuil_mahal), 'Color', C_ROSE, 'LineWidth', 1.4);
        hold(axMahal, 'off');
        ylabel(axMahal, 'Score Mahalanobis'); xlabel(axMahal, 'Temps (min)');

        plot(axLissage, t_min, r.son_moy(1:k), 'Color', C_MUTED, 'LineWidth', 1.0); hold(axLissage, 'on');
        plot(axLissage, t_min, r.son_lisse(1:k), 'Color', C_VIOLET, 'LineWidth', 2.2); hold(axLissage, 'off');
        ylabel(axLissage, 'Bruit (dB)'); xlabel(axLissage, 'Temps (min)');

        ref_n = min(k, 90);
        scatter(axCorr, r.vent(1:ref_n), r.son_moy(1:ref_n), 30, C_CYAN, 'filled'); hold(axCorr, 'on');
        if k > 90, scatter(axCorr, r.vent(91:k), r.son_moy(91:k), 38, C_ROSE, 'filled'); end
        hold(axCorr, 'off');
        xlabel(axCorr, 'Ventilateur [CSV] (%)'); ylabel(axCorr, 'Bruit [ESP32] (dB)');

        plot(axRulProj, t_min, r.temp_lisse(1:k), 'Color', C_CYAN, 'LineWidth', 2.2); hold(axRulProj, 'on');
        yline(axRulProj, r.TEMP_CRITIQUE, '-', 'Seuil Critique 65 C', 'Color', C_ROSE, 'LineWidth', 1.5);
        if ~isnan(r.rul_thermique(k)) && r.rul_thermique(k) < 180
            t_f = [t_min(end), t_min(end) + r.rul_thermique(k)];
            plot(axRulProj, t_f, [r.temp_lisse(k), r.TEMP_CRITIQUE], '--', 'Color', C_AMBER, 'LineWidth', 2.2);
            plot(axRulProj, t_f(2), r.TEMP_CRITIQUE, 'o', 'MarkerSize', 9, 'MarkerFaceColor', C_ROSE, 'MarkerEdgeColor', 'white');
        end
        hold(axRulProj, 'off');
        ylim(axRulProj, [40 70]); xlabel(axRulProj, 'Temps (min)'); ylabel(axRulProj, 'Temp. (C)');

        scatter(axCyber, r.cpu(1:ref_n), r.net_in(1:ref_n), 30, C_EMERALD, 'filled'); hold(axCyber, 'on');
        if k > 90, scatter(axCyber, r.cpu(91:k), r.net_in(91:k), 38, C_ROSE, 'filled'); end
        hold(axCyber, 'off');
        xlabel(axCyber, 'Charge CPU (GHz)'); ylabel(axCyber, 'Reseau Entrant (Mbit/s)');

        S.idx = S.idx + 1;
        if S.idx > numel(r.t), S.idx = 30; end
    end

    function ajouter_log(r, k)
        h_str = datestr(now, 'HH:MM:SS');
        if ~isempty(S.logs) && strcmp(S.logs{end, 1}, h_str), return; end
        if r.score_cyber(k) > r.seuil_cyber
            cat = 'Cybersecurite';
        elseif ~isnan(r.rul_globale(k)) && r.rul_globale(k) < 30
            cat = 'RUL Critique';
        else
            cat = 'Multivarie';
        end
        S.logs(end+1, :) = {h_str, cat, char(r.causes(k)), 'CRITIQUE'};
        tblLogs.Data = S.logs;
    end

    function exporter_logs()
        if isempty(S.logs), return; end
        writetable(cell2table(S.logs, 'VariableNames', {'Heure','Categorie','Diagnostic','Gravite'}), ...
            'journal_incidents_serveur_cri.csv', 'Delimiter', ';');
    end

    function fermer_proprement()
        if isvalid(tmr), stop(tmr); delete(tmr); end
        delete(fig);
    end
end

%% Fonctions reseau, file FIFO ESP32 et interface

function [nouveaux, derniere_cle_out] = charger_paquet_esp32_fifo(url_base, key, derniere_cle_in)
    nouveaux = struct('cle', {}, 'son_db', {}, 'heure', {}, 'temps_s', {});
    derniere_cle_out = derniere_cle_in;
    try
        opts = weboptions('Timeout', 1.5, 'HeaderFields', { ...
            'apikey', key; 'Authorization', ['Bearer ' key]});
        d = webread([url_base '/rest/v1/mesures_son_cri?select=date,heure,temps_s,son_db&order=date.desc,heure.desc&limit=12'], opts);
        if ~isstruct(d) || isempty(d), return; end

        % Tri chronologique croissant (ancien -> recent) pour consommer 48, 50, 52, 54 dans l'ordre
        d = flipud(d);
        for i = 1:numel(d)
            if isempty(d(i).son_db), continue; end
            cle_i = string(d(i).date) + "_" + string(d(i).heure) + "_" + string(d(i).temps_s);
            if strlength(derniere_cle_out) == 0 || cle_i > derniere_cle_out
                item.cle     = cle_i;
                item.son_db  = double(d(i).son_db);
                item.heure   = char(string(d(i).heure));
                item.temps_s = double(d(i).temps_s);
                nouveaux(end+1) = item; %#ok<AGROW>
                derniere_cle_out = cle_i;
            end
        end
    catch
    end
end

function [ok, latence_ms] = synchroniser_supabase_hybride(url_base, key, r, k, src_son, son_ts, ecrire_histo)
    ok = false; latence_ms = 0;
    t0 = tic;
    try
        etats = {'NORMAL', 'VIGILANCE', 'ALERTE CRITIQUE'};
        commun = struct( ...
            'pc_timestamp',       datestr(now, 'yyyy-mm-dd HH:MM:SS'), ...
            't_sim_min',          round(r.t(k) / 60.0, 2), ...
            'cpu_ghz',            round(r.cpu(k), 2), ...
            'puissance_w',        round(r.puiss(k), 1), ...
            'temp_c',             round(r.temp(k), 1), ...
            'vent_pct',           round(r.vent(k), 1), ...
            'net_mbps',           round(r.net_in(k), 2), ...
            'net_out_mbps',       round(r.net_out(k), 2), ...
            'disk_go',            round(r.disk_go(k), 1), ...
            'ram_swap_mo',        round(r.ram_swap(k), 1), ...
            'ssh_echec_min',      round(r.ssh_echec(k), 1), ...
            'son_db',             round(r.son_moy(k), 1), ...
            'son_source',         src_son, ...
            'score_mahal',        round(r.score_mahal(k), 2), ...
            'seuil_mahal',        round(r.seuil_mahal, 2), ...
            'score_cyber',        round(r.score_cyber(k), 2), ...
            'rul_thermique_min',  ternaire(isnan(r.rul_thermique(k)), -1, round(r.rul_thermique(k), 1)), ...
            'rul_bas',            ternaire(isnan(r.rul_bas(k)), -1, round(r.rul_bas(k), 1)), ...
            'rul_haut',           ternaire(isnan(r.rul_haut(k)), -1, round(r.rul_haut(k), 1)), ...
            'rul_stockage_min',   ternaire(isnan(r.rul_stockage(k)), -1, round(r.rul_stockage(k), 1)), ...
            'rul_memoire_min',    ternaire(isnan(r.rul_memoire(k)), -1, round(r.rul_memoire(k), 1)), ...
            'rul_globale_min',    ternaire(isnan(r.rul_globale(k)), -1, round(r.rul_globale(k), 1)), ...
            'composant_critique', char(r.comp_critique(k)), ...
            'pente_temp',         round(r.pente_C_min(k), 3), ...
            'indice_sante',       r.indice_sante(k), ...
            'etat_code',          r.etat_alerte(k), ...
            'etat_texte',         etats{r.etat_alerte(k) + 1}, ...
            'cause_probable',     char(r.causes(k)), ...
            'scenario',           r.scenario ...
        );

        % 1. UPSERT sur la table etat_courant_cri (ligne unique id=1)
        payload_live = commun;
        payload_live.id = 1;
        payload_live.updated_at = datestr(now, 'yyyy-mm-ddTHH:MM:SSZ');
        payload_live.son_temps_s = round(son_ts);

        opts_upsert = weboptions('MediaType', 'application/json', 'RequestMethod', 'post', 'Timeout', 1.5, ...
            'HeaderFields', {'apikey', key; 'Authorization', ['Bearer ' key]; ...
                             'Prefer', 'resolution=merge-duplicates,return=minimal'});
        webwrite([url_base '/rest/v1/etat_courant_cri?on_conflict=id'], payload_live, opts_upsert);

        % 2. INSERT dans surveillance_serveur_cri uniquement toutes les 5 s ou sur alerte
        if ecrire_histo
            opts_ins = weboptions('MediaType', 'application/json', 'RequestMethod', 'post', 'Timeout', 1.5, ...
                'HeaderFields', {'apikey', key; 'Authorization', ['Bearer ' key]; 'Prefer', 'return=minimal'});
            webwrite([url_base '/rest/v1/surveillance_serveur_cri'], commun, opts_ins);
        end

        ok = true;
        latence_ms = round(toc(t0) * 1000);
    catch
    end
end

function envoyer_webhook_alerte(webhook_url, r, k)
    try
        msg = sprintf('[ALERTE CRITIQUE SERVEUR CRI] %s | Score Mahalanobis: %.2f | RUL: %.1f min | Sante: %d%%', ...
            char(r.causes(k)), r.score_mahal(k), r.rul_globale(k), r.indice_sante(k));
        body = struct('content', msg, 'text', msg);
        opts = weboptions('MediaType', 'application/json', 'RequestMethod', 'post', 'Timeout', 2.0);
        webwrite(webhook_url, body, opts);
    catch
    end
end

function cause = diagnostiquer_cause_live(z_vec, pente_temp, rul_th, rul_dk, etat)
    if etat == 0
        cause = "Fonctionnement nominal - parametres physiques, acoustiques et reseau coherents";
        return;
    end
    if z_vec(7) > 3.5
        cause = "Rafale d'echecs SSH (attaque par force brute detectee)";
    elseif z_vec(5) > 4.0
        cause = "Saturation trafic reseau entrant (suspicion attaque DDoS)";
    elseif z_vec(1) > 3.5 && z_vec(2) > 3.0 && z_vec(5) < 1.5
        cause = "Charge CPU et puissance elevees sans trafic reseau (suspicion minage)";
    elseif z_vec(6) > 3.5 && z_vec(4) < 1.5
        cause = "Hausse sonore sans acceleration ventilateur (usure roulement probable)";
    elseif ~isnan(rul_dk) && rul_dk < 45
        cause = "Saturation rapide de l'espace Datastore (purge ou extension requise)";
    elseif pente_temp > 0.25 || z_vec(3) > 3.5 || (~isnan(rul_th) && rul_th < 30)
        cause = "Derive thermique persistante (obstruction flux d'air ou refroidissement)";
    else
        cause = "Rupture de correlation multivariee detectee entre les capteurs";
    end
end

function txt = formater_rul(prefixe, val)
    if isnan(val)
        txt = [prefixe ' : Stable'];
    else
        txt = sprintf('%s : %.1f min', prefixe, val);
    end
end

function ax = creer_axe(parent, row, col, titre, c_bg, c_txt, c_grid)
    ax = uiaxes(parent, 'BackgroundColor', c_bg, 'XColor', c_grid, 'YColor', c_grid, ...
        'GridColor', [0.22 0.28 0.38], 'GridAlpha', 0.45, 'Box', 'on');
    ax.Layout.Row = row; ax.Layout.Column = col;
    title(ax, titre, 'Color', c_txt, 'FontSize', 11, 'FontWeight', 'bold');
    grid(ax, 'on');
end

function lblVal = creer_kpi(parentGrid, row, col, titre, valInit, c_accent, c_card, c_muted)
    p = uipanel(parentGrid, 'BackgroundColor', c_card, 'BorderType', 'line');
    p.Layout.Row = row; p.Layout.Column = col;
    g = uigridlayout(p, [2, 1]); g.RowHeight = {20, '1x'}; g.Padding = [10 6 10 6];
    g.BackgroundColor = c_card;
    uilabel(g, 'Text', titre, 'FontSize', 10, 'FontWeight', 'bold', 'FontColor', c_muted);
    lblVal = uilabel(g, 'Text', valInit, 'FontSize', 18, 'FontWeight', 'bold', 'FontColor', c_accent);
end

function out = ternaire(cond, vTrue, vFalse)
    if cond, out = vTrue; else, out = vFalse; end
end