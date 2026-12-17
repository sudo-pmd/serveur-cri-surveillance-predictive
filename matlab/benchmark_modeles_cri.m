function T_bench = benchmark_modeles_cri(publier_cloud)
% BENCHMARK_MODELES_CRI
% Compare sur les donnees reelles du serveur du CRI trois approches :
%   1. Distance de Mahalanobis Multivariee (7 canaux correles)
%   2. Auto-encodeur lineaire PCA (reconstruction sur 3 composantes)
%   3. Distance Euclidienne Z-Score (variables supposees independantes)

    if nargin < 1 || isempty(publier_cloud)
        publier_cloud = true;
    end

    res = analyser_serveur_cri('', 'normal', false);
    t = res.t;
    X_sain = res.X_sain;
    N = size(X_sain, 1);
    ref = res.ref;

    mu  = res.mu_ref;
    sig = res.sig_ref;
    Z_sain = (X_sain - mu) ./ sig;
    Z_sain(~isfinite(Z_sain)) = 0;

    % Injection d'une derive thermique + usure roulement APRES la fenetre saine
    X_panne = X_sain;
    idx0 = find(~ref, 1, 'first');
    if isempty(idx0)
        idx0 = max(1, min(N, round(0.75 * N)));
    end
    dt_m = (t(idx0:N) - t(idx0)) / 60.0;
    X_panne(idx0:N, 3) = X_panne(idx0:N, 3) + 0.75 * dt_m; % Temp stockage
    X_panne(idx0:N, 4) = X_panne(idx0:N, 4) - 0.25 * dt_m; % Ventilateur
    X_panne(idx0:N, 6) = X_panne(idx0:N, 6) + 0.45 * dt_m; % Bruit ESP32

    Z_panne = (X_panne - mu) ./ sig;
    Z_panne(~isfinite(Z_panne)) = 0;

    temp0 = X_sain(idx0, 3);
    if ~isfinite(temp0), temp0 = mu(3); end
    t_critique_s = t(idx0) + (max(0, 65.0 - temp0) / 0.75) * 60.0;

    n_rep = 200;

    % Modele 1 : Distance de Mahalanobis
    inv_cov = res.inv_cov;
    t0 = tic;
    for r = 1:n_rep
        s1_sain  = sqrt(max(0, sum((Z_sain * inv_cov) .* Z_sain, 2)));
        s1_panne = sqrt(max(0, sum((Z_panne * inv_cov) .* Z_panne, 2)));
    end
    ms1 = (toc(t0) / (n_rep * N)) * 1000;
    th1 = quantile_local(s1_sain(ref), 0.99) * 1.25;

    % Modele 2 : Auto-encodeur lineaire (PCA 3 composantes)
    Z_ref = Z_sain(ref, :);
    [~, ~, V] = svd(Z_ref, 'econ');
    k_pca = min(3, size(V, 2));
    W_pca = V(:, 1:k_pca);
    t0 = tic;
    for r = 1:n_rep
        d_sain  = Z_sain  - (Z_sain  * W_pca) * W_pca';
        d_panne = Z_panne - (Z_panne * W_pca) * W_pca';
        s2_sain  = sqrt(sum(d_sain.^2, 2));
        s2_panne = sqrt(sum(d_panne.^2, 2));
    end
    ms2 = (toc(t0) / (n_rep * N)) * 1000;
    th2 = quantile_local(s2_sain(ref), 0.99) * 1.25;

    % Modele 3 : Distance Euclidienne Z-Score
    t0 = tic;
    for r = 1:n_rep
        s3_sain  = sqrt(sum(Z_sain.^2, 2));
        s3_panne = sqrt(sum(Z_panne.^2, 2));
    end
    ms3 = (toc(t0) / (n_rep * N)) * 1000;
    th3 = quantile_local(s3_sain(ref), 0.99) * 1.25;

    [av1, det1, fp1, auc1] = evaluer_perf(t, s1_sain, s1_panne, th1, idx0, t_critique_s);
    [av2, det2, fp2, auc2] = evaluer_perf(t, s2_sain, s2_panne, th2, idx0, t_critique_s);
    [av3, det3, fp3, auc3] = evaluer_perf(t, s3_sain, s3_panne, th3, idx0, t_critique_s);

    Modeles = {'Distance de Mahalanobis (Retenue)'; ...
               'Auto-encodeur PCA (3 comp.)'; ...
               'Distance Euclidienne Z'};
    Temps_ms          = round([ms1; ms2; ms3], 4);
    Avance_min        = round([av1; av2; av3], 1);
    Detection_pct     = round([det1; det2; det3], 1);
    Faux_Positifs_pct = round([fp1; fp2; fp3], 2);
    AUC               = round([auc1; auc2; auc3], 3);
    Commentaires = { ...
        sprintf('Capture les correlations physiques inter-capteurs en %.4f ms par mesure', ms1); ...
        'Bon compromis non-supervise mais sensible a la dimension latente'; ...
        'Ignore les correlations : detecte plus tard les pannes couplees'};

    T_bench = table(Modeles, Temps_ms, Avance_min, Detection_pct, Faux_Positifs_pct, AUC, Commentaires);

    if publier_cloud
        publier_benchmark_supabase(T_bench);
    end
end

function [avance_min, taux_det, taux_fp, auc_val] = evaluer_perf(t, s_sain, s_panne, seuil, idx0, t_crit)
    N = numel(t);
    depasse = s_panne > seuil;
    conf = false(N, 1);
    if N >= 3
        conf(3:N) = depasse(3:N) & depasse(2:N-1) & depasse(1:N-2);   % 3 fenetres consecutives
    end
    idx_det = find(conf & ((1:N)' >= idx0), 1, 'first');
    if isempty(idx_det)
        avance_min = 0;
    else
        avance_min = max(0, (t_crit - t(idx_det)) / 60.0);
    end

    pos = s_panne(idx0:end);
    pos = pos(isfinite(pos));
    neg = s_sain(isfinite(s_sain));

    if isempty(pos) || isempty(neg)
        taux_det = 0; taux_fp = 0; auc_val = 0.5;
        return;
    end

    taux_det = mean(pos > seuil) * 100.0;
    taux_fp  = mean(neg > seuil) * 100.0;

    % Aire sous la courbe ROC (Mann-Whitney par rangs moyens en O(n log n))
    vals = [pos(:); neg(:)];
    n_pos = numel(pos);
    n_neg = numel(neg);
    [vs, ord] = sort(vals);
    rangs = zeros(size(vs));
    i = 1;
    n_tot = numel(vs);
    while i <= n_tot
        j = i;
        while j < n_tot && vs(j + 1) == vs(i)
            j = j + 1;
        end
        rangs(i:j) = 0.5 * (i + j);
        i = j + 1;
    end
    est_pos = ord <= n_pos;
    somme_rangs_pos = sum(rangs(est_pos));
    auc_val = (somme_rangs_pos - n_pos * (n_pos + 1) / 2.0) / (n_pos * n_neg);
end

function q = quantile_local(v, p)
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

function publier_benchmark_supabase(T_bench)
    URL = 'https://dpmtkovjdzoptvsruzpn.supabase.co';
    KEY = 'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6ImRwbXRrb3ZqZHpvcHR2c3J1enBuIiwicm9sZSI6ImFub24iLCJpYXQiOjE3OTcyNjc1OTMsImV4cCI6MjExMjg0MzU5M30.mNd6N7ygFXY4ZiUgVY2NF38yBe8pI0pIAsjbuCduwG8';

    try
        % 1. DELETE via matlab.net.http (gere correctement HTTP 204 No Content)
        headers_del = [ ...
            matlab.net.http.HeaderField('apikey', KEY), ...
            matlab.net.http.HeaderField('Authorization', ['Bearer ' KEY]), ...
            matlab.net.http.HeaderField('Prefer', 'return=minimal')];
        req_del = matlab.net.http.RequestMessage(matlab.net.http.RequestMethod.DELETE, headers_del);
        http_opts = matlab.net.http.HTTPOptions('ConnectTimeout', 4);
        resp_del = req_del.send([URL '/rest/v1/benchmark_serveur_cri?id=gt.0'], http_opts);

        code_del = double(resp_del.StatusCode);
        if code_del < 200 || code_del >= 300
            warning('benchmark_modeles_cri:DeleteEchoue', ...
                    'Suppression benchmark_serveur_cri HTTP %d : publication annulee.', code_del);
            return;
        end

        % 2. Insertion en lot unique (tableau JSON)
        n_rows = height(T_bench);
        rows = repmat(struct( ...
            'modele', '', 'temps_calcul_ms', 0, 'avance_detection_min', 0, ...
            'taux_detection_pct', 0, 'taux_faux_positifs_pct', 0, ...
            'score_auc', 0, 'commentaire', ''), n_rows, 1);

        for i = 1:n_rows
            rows(i).modele                 = T_bench.Modeles{i};
            rows(i).temps_calcul_ms        = T_bench.Temps_ms(i);
            rows(i).avance_detection_min   = T_bench.Avance_min(i);
            rows(i).taux_detection_pct     = T_bench.Detection_pct(i);
            rows(i).taux_faux_positifs_pct = T_bench.Faux_Positifs_pct(i);
            rows(i).score_auc              = T_bench.AUC(i);
            rows(i).commentaire            = T_bench.Commentaires{i};
        end

        % POST en octets bruts (meme methode que le dashboard, evite tout double encodage JSON)
        json_bytes = unicode2native(jsonencode(rows), 'UTF-8');
        headers_post = [ ...
            matlab.net.http.HeaderField('apikey', KEY), ...
            matlab.net.http.HeaderField('Authorization', ['Bearer ' KEY]), ...
            matlab.net.http.HeaderField('Content-Type', 'application/json; charset=utf-8'), ...
            matlab.net.http.HeaderField('Prefer', 'return=minimal')];
        body = matlab.net.http.MessageBody();
        body.Payload = json_bytes(:)';
        req_post = matlab.net.http.RequestMessage('POST', headers_post, body);
        resp_post = req_post.send([URL '/rest/v1/benchmark_serveur_cri'], http_opts);
        code_post = double(resp_post.StatusCode);
        if code_post < 200 || code_post >= 300
            warning('benchmark_modeles_cri:InsertEchoue', ...
                    'Insertion benchmark_serveur_cri HTTP %d.', code_post);
        end
    catch ME
        warning('benchmark_modeles_cri:CloudError', ...
                'Impossible de publier benchmark_serveur_cri : %s', ME.message);
    end
end