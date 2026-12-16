function res = analyser_serveur_cri(fichier_csv, scenario, utiliser_supabase)
% ANALYSER_SERVEUR_CRI
% Traitement des signaux du serveur du CRI (7 canaux dont acoustique ESP32 et logs SSH).
% Reconstitue la puissance depuis Energie_Wh, aligne la grille temporelle a 20 s,
% calcule la distance de Mahalanobis, le score cyber, la RUL multi-composants
% (thermique, stockage, memoire) et identifie la cause probable d'incident.

    if nargin < 1 || isempty(fichier_csv)
        fichier_csv = 'mesures-avancees-serveur-20261210-2233.csv';
    end
    if nargin < 2 || isempty(scenario)
        scenario = 'normal';
    end
    if nargin < 3
        utiliser_supabase = true;
    end

    % 1. Lecture du fichier CSV serveur (separateur ';' et virgule decimale)
    opts = detectImportOptions(fichier_csv, 'Delimiter', ';', 'DecimalSeparator', ',');
    opts.VariableNamingRule = 'preserve';
    T = readtable(fichier_csv, opts);

    t_brut = double(T.temps_s);
    % Chaque releve couvre 20 s : P(W) = Energie_Wh * 3600 / 20
    P_brut = double(T.Energie_Wh) * 180.0;

    % 2. Alignement sur une grille reguliere de 20 secondes
    dt = 20;
    t = (0 : dt : max(t_brut))';
    N = numel(t);

    cpu      = interpoler_signal(t_brut, double(T.CPU_utilise_GHz), t);
    puiss    = interpoler_signal(t_brut, P_brut, t);
    temp     = interpoler_signal(t_brut, double(T.Temp_stockage_max_C), t);
    vent     = interpoler_signal(t_brut, double(T.Ventilateur_max_pct), t);
    net_in   = interpoler_signal(t_brut, double(T.Reseau_entrant_Mbit_s), t);
    net_out  = interpoler_signal(t_brut, double(T.Reseau_sortant_Mbit_s), t);
    disk_go  = interpoler_signal(t_brut, double(T.Datastore_libre_Go), t);
    ram_swap = interpoler_signal(t_brut, double(T.RAM_swap_Mo), t);

    if isdatetime(T.date) && isduration(T.heure)
        t0_dt = T.date(1) + T.heure(1);
    else
        t0_dt = datetime([char(string(T.date(1))) ' ' char(string(T.heure(1)))], ...
                         'InputFormat', 'yyyy-MM-dd HH:mm:ss');
    end
    horodatage = t0_dt + seconds(t);

    % 3. Recuperation du 6e canal (bruit ESP32) et du 7e canal (logs SSH / Syslog)
    [son_moy, son_max, source_son] = recuperer_son_esp32(horodatage, vent, cpu, utiliser_supabase);
    ssh_echec = charger_logs_securite(t, N);

    % 4. Injection d'un scenario de test apres la fenetre saine (t >= 3000 s)
    idx_debut = find(t >= 3000, 1, 'first');
    if isempty(idx_debut), idx_debut = round(0.6 * N); end

    switch lower(scenario)
        case 'panne_thermique'
            for i = idx_debut:N
                dt_min = (t(i) - t(idx_debut)) / 60.0;
                temp(i)    = temp(i) + 0.75 * dt_min;
                vent(i)    = max(15.0, vent(i) - 0.25 * dt_min);
                son_moy(i) = son_moy(i) + 0.45 * dt_min;
                son_max(i) = son_max(i) + 0.55 * dt_min;
            end

        case 'usure_ventilateur'
            for i = idx_debut:N
                dt_min = (t(i) - t(idx_debut)) / 60.0;
                son_moy(i) = son_moy(i) + 0.65 * dt_min;
                son_max(i) = son_max(i) + 0.80 * dt_min;
                temp(i)    = temp(i) + 0.20 * dt_min;
            end

        case 'saturation_stockage'
            % Fuite de logs / sauvegarde saturee : perte rapide d'espace disque
            for i = idx_debut:N
                dt_min = (t(i) - t(idx_debut)) / 60.0;
                disk_go(i) = max(5.0, disk_go(i) - 14.5 * dt_min);
            end

        case 'cyber_minage'
            for i = idx_debut:N
                cpu(i)   = cpu(i) + 3.8;
                puiss(i) = puiss(i) + 28.0;
                temp(i)  = temp(i) + 0.18 * ((t(i) - t(idx_debut)) / 60.0);
            end

        case 'cyber_ddos'
            for i = idx_debut:N
                net_in(i) = net_in(i) + 35.0 + 5.0 * sin(i);
                cpu(i)    = cpu(i) + 1.4;
            end

        case 'cyber_bruteforce'
            % Rafale de tentatives SSH echouees detectees dans auth.log
            for i = idx_debut:N
                ssh_echec(i) = ssh_echec(i) + 24.0 + 4.0 * sin(i);
                cpu(i)       = cpu(i) + 0.6;
            end
    end

    % 5. Normalisation sur la reference saine (0..1800 s) et Mahalanobis 7 canaux
    noms_canaux = {'CPU (GHz)', 'Puissance (W)', 'Temp. Stockage (C)', ...
                   'Ventilateur (%)', 'Reseau Entrant (Mbit/s)', 'Bruit ESP32 (dB)', 'Echecs SSH (/min)'};
    X = [cpu, puiss, temp, vent, net_in, son_moy, ssh_echec];
    C = size(X, 2);

    ref = (t <= 1800);
    if sum(ref) < 20, ref(1:min(60, N)) = true; end

    mu_ref  = mean(X(ref, :), 1);
    sig_ref = max(std(X(ref, :), 0, 1), 1e-3);

    Z = (X - mu_ref) ./ sig_ref;
    cov_ref = cov(Z(ref, :)) + 1e-3 * eye(C);
    inv_cov = inv(cov_ref);

    score_mahal = sqrt(sum((Z * inv_cov) .* Z, 2));
    seuil_mahal = calculer_quantile(score_mahal(ref), 0.99) * 1.25;

    % 6. Score d'incoherence cyber (Minage + DDoS + Force brute SSH)
    z_cpu = Z(:, 1);
    z_net = Z(:, 5);
    z_ssh = Z(:, 7);
    score_cyber = max(0, z_cpu - 0.6 * max(0, z_net)) + 0.7 * max(0, z_net - 3.0) + 0.8 * max(0, z_ssh - 2.5);
    seuil_cyber = 3.5;

    % 7. Lissage EWMA et calcul de RUL multi-composants (Thermique, Stockage, Memoire)
    TEMP_CRITIQUE = 65.0;
    DISK_SEUIL_GO = 50.0;   % Seuil critique avant blocage ecriture (1 % du datastore)
    SWAP_CRITIQUE = 2048.0; % Seuil critique swap memoire (Mo)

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

    fenetre_rul = 30; % 10 minutes glissantes
    for i = fenetre_rul:N
        idx_w  = (i - fenetre_rul + 1) : i;
        tw_min = t(idx_w) / 60.0;

        % A. RUL Thermique
        yw = temp_lisse(idx_w);
        p = polyfit(tw_min, yw, 1);
        a = p(1);
        pente_C_min(i) = a;
        sigma_res = max(std(yw - polyval(p, tw_min)), 0.15);

        if temp(i) >= TEMP_CRITIQUE
            rul_thermique(i) = 0; rul_bas(i) = 0; rul_haut(i) = 0;
        elseif a > 0.08
            r_est  = (TEMP_CRITIQUE - temp_lisse(i)) / a;
            a_haut = a + 0.12 * sigma_res;
            a_bas  = max(0.03, a - 0.12 * sigma_res);
            rul_thermique(i) = min(1440, max(0, r_est));
            rul_bas(i)       = min(1440, max(0, (TEMP_CRITIQUE - temp_lisse(i)) / a_haut));
            rul_haut(i)      = min(1440, max(0, (TEMP_CRITIQUE - temp_lisse(i)) / a_bas));
        end

        % B. RUL Stockage (regression sur Datastore_libre_Go)
        dw = disk_lisse(idx_w);
        pd = polyfit(tw_min, dw, 1);
        ad = pd(1); % Doit etre negatif si le disque se remplit
        if disk_go(i) <= DISK_SEUIL_GO
            rul_stockage(i) = 0;
        elseif ad < -0.5
            rul_stockage(i) = min(1440, max(0, (disk_lisse(i) - DISK_SEUIL_GO) / abs(ad)));
        end

        % C. RUL Memoire / Swap
        sw = swap_lisse(idx_w);
        ps = polyfit(tw_min, sw, 1);
        as = ps(1);
        if ram_swap(i) >= SWAP_CRITIQUE
            rul_memoire(i) = 0;
        elseif as > 5.0
            rul_memoire(i) = min(1440, max(0, (SWAP_CRITIQUE - swap_lisse(i)) / as));
        end

        % Synthese RUL globale (minimum des composants actifs)
        candidats = [rul_thermique(i), rul_stockage(i), rul_memoire(i)];
        noms_comp = ["Thermique (Stockage)", "Espace Disque (Datastore)", "Memoire (Swap)"];
        [val_min, idx_min] = min(candidats, [], 'omitnan');
        if ~isnan(val_min)
            rul_globale(i) = val_min;
            comp_critique(i) = noms_comp(idx_min);
        end
    end

    % 8. Confirmation sur 3 fenetres consecutives et diagnostic
    brut_alerte = (score_mahal > seuil_mahal) | (score_cyber > seuil_cyber) | (rul_globale < 30);
    etat_alerte = zeros(N, 1);
    indice_sante = zeros(N, 1);
    causes = strings(N, 1);

    for i = 1:N
        if brut_alerte(i)
            if i >= 3 && brut_alerte(i-1) && brut_alerte(i-2)
                etat_alerte(i) = 2;
            else
                etat_alerte(i) = 1;
            end
        end
        indice_sante(i) = max(0, min(100, round(100 * exp(-max(0, score_mahal(i) - 2.0) / 15.0))));
        causes(i) = diagnostiquer_cause(Z(i, :), pente_C_min(i), rul_thermique(i), rul_stockage(i), etat_alerte(i));
    end

    % 9. Assemblage de la structure de sortie
    res.t                  = t;
    res.horodatage         = horodatage;
    res.X                  = X;
    res.Z                  = Z;
    res.mu_ref             = mu_ref;
    res.sig_ref            = sig_ref;
    res.inv_cov            = inv_cov;
    res.noms_canaux        = noms_canaux;
    res.cpu                = cpu;
    res.puiss              = puiss;
    res.temp               = temp;
    res.temp_lisse         = temp_lisse;
    res.vent               = vent;
    res.net_in             = net_in;
    res.net_out            = net_out;
    res.disk_go            = disk_go;
    res.ram_swap           = ram_swap;
    res.ssh_echec          = ssh_echec;
    res.son_moy            = son_moy;
    res.son_max            = son_max;
    res.son_lisse          = son_lisse;
    res.source_son         = source_son;
    res.score_mahal        = score_mahal;
    res.seuil_mahal        = seuil_mahal;
    res.score_cyber        = score_cyber;
    res.seuil_cyber        = seuil_cyber;
    res.rul_thermique      = rul_thermique;
    res.rul_bas            = rul_bas;
    res.rul_haut           = rul_haut;
    res.rul_stockage       = rul_stockage;
    res.rul_memoire        = rul_memoire;
    res.rul_globale        = rul_globale;
    res.comp_critique      = comp_critique;
    res.pente_C_min        = pente_C_min;
    res.TEMP_CRITIQUE      = TEMP_CRITIQUE;
    res.etat_alerte        = etat_alerte;
    res.indice_sante       = indice_sante;
    res.causes             = causes;
    res.scenario           = scenario;
end

%% Fonctions utilitaires locales

function y_clean = interpoler_signal(t_brut, y_brut, t_cible)
    valide = ~isnan(y_brut) & ~isnan(t_brut);
    [tu, idx] = unique(t_brut(valide));
    yu = y_brut(valide);
    yu = yu(idx);
    y_clean = interp1(tu, yu, t_cible, 'linear', 'extrap');
end

function y_lisse = filtrer_ewma(y, alpha)
    y_lisse = zeros(size(y));
    y_lisse(1) = y(1);
    for k = 2:numel(y)
        y_lisse(k) = alpha * y(k) + (1 - alpha) * y_lisse(k-1);
    end
end

function q = calculer_quantile(v, p)
    v = sort(v(~isnan(v)));
    if isempty(v), q = 1; return; end
    idx = max(1, min(numel(v), round(p * numel(v))));
    q = v(idx);
end

function ssh_vec = charger_logs_securite(t, N)
    % Lit un fichier logs_systeme.csv s'il est present, sinon simule le bruit de fond normal (0-1 echec/min)
    if isfile('logs_systeme.csv')
        try
            Tl = readtable('logs_systeme.csv');
            ssh_vec = interpoler_signal(double(Tl.temps_s), double(Tl.ssh_echec_min), t);
            return;
        catch
        end
    end
    rng(12);
    ssh_vec = max(0, round(0.3 + 0.5 * randn(N, 1)));
end

function cause = diagnostiquer_cause(z_vec, pente_temp, rul_th, rul_dk, etat)
    if etat == 0
        cause = "Fonctionnement nominal - parametres physiques, acoustiques et reseau coherents";
        return;
    end
    if z_vec(7) > 3.5
        cause = "Rafale d'echecs d'authentification SSH (attaque par force brute detectee)";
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

function [son_moy, son_max, source] = recuperer_son_esp32(horodatage, vent, cpu, utiliser_supabase)
    N = numel(horodatage);
    SUPABASE_URL = 'https://dpmtkovjdzoptvsruzpn.supabase.co';
    SUPABASE_KEY = 'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6ImRwbXRrb3ZqZHpvcHR2c3J1enBuIiwicm9sZSI6ImFub24iLCJpYXQiOjE3OTcyNjc1OTMsImV4cCI6MjExMjg0MzU5M30.mNd6N7ygFXY4ZiUgVY2NF38yBe8pI0pIAsjbuCduwG8';

    if utiliser_supabase
        try
            opts = weboptions('Timeout', 4, 'HeaderFields', { ...
                'apikey', SUPABASE_KEY; 'Authorization', ['Bearer ' SUPABASE_KEY]});
            url = [SUPABASE_URL '/rest/v1/mesures_son_cri?select=date,heure,son_db&order=temps_s.desc&limit=1500'];
            data = webread(url, opts);

            if isstruct(data) && numel(data) >= 10
                M = numel(data);
                dt_str = strings(M, 1);
                db_sup = nan(M, 1);
                for j = 1:M
                    dt_str(j) = string(data(j).date) + " " + string(data(j).heure);
                    if ~isempty(data(j).son_db)
                        db_sup(j) = double(data(j).son_db);
                    end
                end
                valide = ~isnan(db_sup);
                dt_sup = datetime(dt_str(valide), 'InputFormat', 'yyyy-MM-dd HH:mm:ss');
                db_sup = db_sup(valide);

                son_moy = nan(N, 1);
                son_max = nan(N, 1);
                correspondances = 0;
                for i = 1:N
                    masque = abs(seconds(dt_sup - horodatage(i))) <= 10;
                    if any(masque)
                        son_moy(i) = mean(db_sup(masque));
                        son_max(i) = max(db_sup(masque));
                        correspondances = correspondances + 1;
                    end
                end

                if correspondances >= 5
                    son_moy = interpoler_signal((1:N)', son_moy, (1:N)');
                    son_max = interpoler_signal((1:N)', son_max, (1:N)');
                    source = sprintf('Supabase ESP32 synchronise (%d fenetres)', correspondances);
                    return;
                elseif ~isempty(db_sup)
                    db_flip = flipud(db_sup);
                    idx_rep = mod((0:N-1)', numel(db_flip)) + 1;
                    son_moy = db_flip(idx_rep);
                    son_max = son_moy + 1.2;
                    source = sprintf('Supabase ESP32 reel (%d mesures)', numel(db_sup));
                    return;
                end
            end
        catch
        end
    end

    rng(7);
    son_moy = round(41.5 + 1.8 * (vent - 31.0) + 0.45 * cpu + 0.4 * randn(N, 1), 1);
    son_max = son_moy + round(abs(0.8 * randn(N, 1)), 1);
    source = 'Profil acoustique calibre (hors ligne)';
end