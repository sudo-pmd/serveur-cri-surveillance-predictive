# Un serveur sous surveillance : détecter les anomalies et prévoir la panne du serveur du CRI à partir de ses signaux

Projet de Traitement du Signal - DIC1 Génie Informatique et Télécommunications (GIT)  
École Polytechnique de Thiès (EPT) - Décembre 2026  

**Équipe projet :** Cherif Boun Oumar Diallo, Papa Mamadou Diop, Ouleye Baba Ly  
**Dashboard Web en ligne :** https://serveur-cri-surveillance.vercel.app

---

## 1. Présentation générale

Ce projet met en oeuvre une chaîne complète de surveillance prédictive et de détection d'incidents de cybersécurité appliquée au serveur physique du Centre de Ressources Informatiques (CRI) de l'École Polytechnique de Thiès.

À partir de signaux réels issus du serveur (télémétrie système enregistrée toutes les 20 secondes), d'un capteur acoustique matériel conçu autour d'un microcontrôleur ESP32 (mesure toutes les 2 secondes) et d'un suivi des événements de sécurité (échecs d'authentification SSH), le système réalise quatre opérations :

1. **Prétraitement et alignement temporel :** correction des trous d'échantillonnage, interpolation sur une grille régulière de 20 secondes et reconstitution de la puissance électrique instantanée à partir de l'énergie consommée (`P = Energie_Wh * 3600 / 20`).
2. **Détection d'anomalies multivariées :** calcul de la distance de Mahalanobis sur 7 canaux corrélés après normalisation Z-score sur une période saine de référence (30 premières minutes), avec validation sur 3 fenêtres consécutives pour éliminer les fausses alarmes.
3. **Maintenance prédictive (RUL) :** estimation de la durée de vie restante (Remaining Useful Life) avec intervalle de confiance par régression linéaire glissante sur signaux lissés (filtre exponentiel EWMA) avant franchissement des seuils critiques (température de stockage à 65 °C, saturation de l'espace Datastore et saturation mémoire Swap).
4. **Détection d'intrusions et diagnostic automatique :** identification de la cause probable de chaque incident (dérive thermique, usure mécanique d'un roulement de ventilateur par croisement acoustique, saturation de stockage, minage CPU caché, attaque DDoS ou force brute SSH).

---

## 2. Architecture du système

Le système repose sur une architecture hybride reliant l'acquisition matérielle, le calcul scientifique sous MATLAB et la visualisation distante sur le web :

* **Capteur acoustique matériel (`esp32/CRI_Son_Dashboard.ino`) :** carte ESP32 équipée d'un microphone analogique (échantillonnage à 8 kHz, calcul RMS en dB relatif, étalonnage guidé en mémoire flash, écran LCD 16x2 à 10 pages et envoi asynchrone vers Supabase toutes les 2 secondes).
* **Base de données Cloud (Supabase PostgreSQL) :**
  * `mesures_son_cri` : flux brut temps réel du capteur ESP32.
  * `etat_courant_cri` : état instantané du serveur mis à jour chaque seconde par `UPSERT`.
  * `surveillance_serveur_cri` : historique échantillonné toutes les 5 secondes et journal complet des alertes confirmées.
  * `benchmark_serveur_cri` : résultats comparatifs des algorithmes d'évaluation.
* **Moteur d'analyse et interface locale (`matlab/`) :**
  * `analyser_serveur_cri.m` : pipeline complet de traitement du signal, détection et estimation RUL.
  * `benchmark_modeles_cri.m` : évaluation comparative entre la distance de Mahalanobis, un auto-encodeur linéaire PCA et la distance euclidienne Z-score.
  * `DashboardServeurCRI.m` : interface graphique interactive permettant de rejouer les mesures réelles du serveur CRI tout en fusionnant en direct les échantillons acoustiques de l'ESP32 (file FIFO sans doublon) et en injectant des scénarios de panne ou d'attaque.
* **Supervision web distante (Next.js / Vercel) :** tableau de bord multi-pages accessible sur ordinateur et smartphone, indiquant automatiquement si le poste de calcul MATLAB est actif.

---

## 3. Guide de lancement rapide

### Prérequis
* MATLAB (R2021b ou supérieur, aucune toolbox payante requise).
* Connexion Internet (pour la lecture du flux ESP32 et la publication vers le dashboard web).

### Étapes d'exécution
1. Placer le fichier `donnees/mesures-avancees-serveur-20261210-2233.csv` dans le dossier `matlab/` (ou ajouter les deux dossiers au Path MATLAB).
2. Dans la console MATLAB, lancer le benchmark des modèles :
   ```matlab
   T_bench = benchmark_modeles_cri(true)
