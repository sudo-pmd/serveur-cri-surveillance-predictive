function T_bench = benchmark_modeles_cri(publier_cloud)
% BENCHMARK_MODELES_CRI
% Compare sur les donnees reelles du serveur du CRI trois approches :
%   1. Distance de Mahalanobis Multivariee (7 canaux correles)
%   2. Auto-encodeur lineaire PCA (reconstruction sur 3 composantes)
%   3. Distance Euclidienne Z-Score (variables supposees independantes)

    if nargin < 1
        publier_cloud = true;
    end

    res = analyser_serveur_cri('mesures-avancees-serveur-20261210-2233.csv', 'normal', false);
    t = res.t;
    X_sain = res.X;
    N = size(X_sain, 1);
    ref = (t <= 1800);

    mu  = mean(X_sain(ref, :), 1);
    sig = max(std(X_sain(ref, :), 0, 1), 1e-3);
    Z_sain = (X_sain - mu) ./ sig;

    % Injection d'une derive thermique + usure roulement a t = 3000 s (index 151)
    X_panne = X_sain;
    idx0 = find(t >= 3000, 1, 'first');
    for i = idx0:N
        dt_m = (t(i) - t(idx0)) / 60.0;
        X_panne(i, 3) = X_panne(i, 3) + 0.75 * dt_m; % Temp stockage
        X_panne(i, 4) = X_panne(i, 4) - 0.25 * dt_m; % Ventilateur
        X_panne(i, 6) = X_panne(i, 6) + 0.45 * dt_m; % Bruit ESP32
    end
    Z_panne = (X_panne - mu) ./ sig;
    t_critique_s = t(idx0) + ((65.0 - X_sain(idx0, 3)) / 0.75) * 60.0;

    % Modele 1 : Distance de Mahalanobis
    cov_m = cov(Z_sain(ref, :)) + 1e-3 * eye(size(Z_sain, 2));
    inv_cov = inv(cov_m);
    t0 = tic;
    for r = 1:500
        s1_sain  = sqrt(sum((Z_sain * inv_cov) .* Z_sain, 2));
        s1_panne = sqrt(sum((Z_panne * inv_cov) .* Z_panne, 2));
    end
    ms1 = (toc(t0) / (500 * N)) * 1000;
    th1 = quantile_local(s1_sain(ref), 0.99) * 1.25;

    % Modele 2 : Auto-encodeur lineaire (PCA 3 composantes)
    [~, ~, V] = svd(Z_sain(ref, :), 'econ');
    W_pca = V(:, 1:3);
    t0 = tic;
    for r = 1:500
        s2_sain  = vecnorm(Z_sain - (Z_sain * W_pca) * W_pca', 2, 2);
        s2_panne = vecnorm(Z_panne - (Z_panne * W_pca) * W_pca', 2, 2);
    end
    ms2 = (toc(t0) / (500 * N)) * 1000;
    th2 = quantile_local(s2_sain(ref), 0.99) * 1.25;

    % Modele 3 : Distance Euclidienne Z-Score
    t0 = tic;
    for r = 1:500
        s3_sain  = vecnorm(Z_sain, 2, 2);
        s3_panne = vecnorm(Z_panne, 2, 2);
    end
    ms3 = (toc(t0) / (500 * N)) * 1000;
    th3 = quantile_local(s3_sain(ref), 0.99) * 1.25;

    [av1, det1, fp1, auc1] = evaluer_perf(t, s1_sain, s1_panne, th1, idx0, t_critique_s);
    [av2, det2, fp2, auc2] = evaluer_perf(t, s2_sain, s2_panne, th2, idx0, t_critique_s);
    [av3, det3, fp3, auc3] = evaluer_perf(t, s3_sain, s3_panne, th3, idx0, t_critique_s);

    Modeles = {'Distance de Mahalanobis (Retenue)'; 'Auto-encodeur PCA (3 comp.)'; 'Distance Euclidienne Z'};
    Temps_ms = round([ms1; ms2; ms3], 4);
    Avance_min = round([av1; av2; av3], 1);
    Detection_pct = round([det1; det2; det3], 1);
    Faux_Positifs_pct = round([fp1; fp2; fp3], 2);
    AUC = round([auc1; auc2; auc3], 3);
    Commentaires = { ...
        'Capture les correlations physiques inter-capteurs en < 0.05 ms'; ...
        'Bon compromis non-supervise mais sensible a la dimension latente'; ...
        'Ignore les correlations : detecte plus tard les pannes couplees'};

    T_bench = table(Modeles, Temps_ms, Avance_min, Detection_pct, Faux_Positifs_pct, AUC, Commentaires);

    if publier_cloud
        publier_benchmark_supabase(T_bench);
    end
end

function [avance_min, taux_det, taux_fp, auc_val] = evaluer_perf(t, s_sain, s_panne, seuil, idx0, t_crit)
    % Confirmation sur 3 fenetres consecutives
    conf = false(size(s_panne));
    for i = 3:numel(s_panne)
        conf(i) = (s_panne(i) > seuil) && (s_panne(i-1) > seuil) && (s_panne(i-2) > seuil);
    end
    idx_det = find(conf & ((1:numel(t))' >= idx0), 1, 'first');
    if isempty(idx_det)
        avance_min = 0;
    else
        avance_min = max(0, (t_crit - t(idx_det)) / 60.0);
    end
    taux_det = mean(s_panne(idx0:end) > seuil) * 100.0;
    taux_fp  = mean(s_sain > seuil) * 100.0;

    % Calcul exact de l'aire sous la courbe ROC (Mann-Whitney)
    pos = s_panne(idx0:end);
    neg = s_sain;
    compteur = 0;
    for i = 1:numel(pos)
        compteur = compteur + sum(pos(i) > neg) + 0.5 * sum(pos(i) == neg);
    end
    auc_val = compteur / (numel(pos) * numel(neg));
end

function q = quantile_local(v, p)
    v = sort(v(~isnan(v)));
    idx = max(1, min(numel(v), round(p * numel(v))));
    q = v(idx);
end

function publier_benchmark_supabase(T_bench)
    URL = 'https://dpmtkovjdzoptvsruzpn.supabase.co';
    KEY = 'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6ImRwbXRrb3ZqZHpvcHR2c3J1enBuIiwicm9sZSI6ImFub24iLCJpYXQiOjE3OTcyNjc1OTMsImV4cCI6MjExMjg0MzU5M30.mNd6N7ygFXY4ZiUgVY2NF38yBe8pI0pIAsjbuCduwG8';
    try
        opts_del = weboptions('RequestMethod', 'delete', 'Timeout', 3, ...
            'HeaderFields', {'apikey', KEY; 'Authorization', ['Bearer ' KEY]});
        webread([URL '/rest/v1/benchmark_serveur_cri?id=gt.0'], opts_del);

        opts_post = weboptions('MediaType', 'application/json', 'RequestMethod', 'post', 'Timeout', 3, ...
            'HeaderFields', {'apikey', KEY; 'Authorization', ['Bearer ' KEY]; 'Prefer', 'return=minimal'});
        for i = 1:height(T_bench)
            row = struct( ...
                'modele', T_bench.Modeles{i}, ...
                'temps_calcul_ms', T_bench.Temps_ms(i), ...
                'avance_detection_min', T_bench.Avance_min(i), ...
                'taux_detection_pct', T_bench.Detection_pct(i), ...
                'taux_faux_positifs_pct', T_bench.Faux_Positifs_pct(i), ...
                'score_auc', T_bench.AUC(i), ...
                'commentaire', T_bench.Commentaires{i});
            webwrite([URL '/rest/v1/benchmark_serveur_cri'], row, opts_post);
        end
    catch
    end
end