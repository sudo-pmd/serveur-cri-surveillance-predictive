#include <WiFi.h>
#include <WiFiClientSecure.h>
#include <HTTPClient.h>
#include <WiFiManager.h>      // Bibliotheque "WiFiManager" par tzapu
#include <Preferences.h>
#include <time.h>
#include <Wire.h>
#include <LiquidCrystal_I2C.h>
#include <math.h>
#include <stdarg.h>

// =========================================================================
// PROJET : CRI-SON SERVEUR - Surveillance acoustique du serveur du CRI
//          et envoi temps reel vers Supabase (Optimise alimentation 5V VIN)
//
// ADAPTATIONS POUR MICRO KY-037 ALIMENTE EN 5V (VIN) :
//  1. Zero faux "MIC KO" sur 5V : sur 5V, la tension de repos de A0 monte
//     vers 3,0 V - 3,4 V (3700 - 4095 sur l'ADC). Le code detecte
//     automatiquement le MODE 5V et ne signale MIC KO que si le fil A0
//     est reellement debranche ou a la masse (DC <= 15).
//  2. Reconstruction demi-onde descendante : sur 5V, les cretes hautes
//     peuvent toucher le plafond 4095 (3,3 V), tandis que les cretes
//     descendantes restent intactes. Le calcul exploite l'excursion
//     descendante (x sqrt(2)) pour garder toute la precision acoustique.
//  3. Auto-adaptation du gain 5V / 3.3V : garde GAIN_MICRO = 9.5 par defaut
//     avec mise a l'echelle automatique de l'amplitude 5V.
//  4. Acquisition rapide 256 points (~18 ms) et rafraichissement LCD 75 ms.
//  5. Code 100% ASCII pur (aucun caractere accentue sur le LCD).
// =========================================================================

// --- 1. SUPABASE ---
const char* SUPABASE_URL      = "https://dpmtkovjdzoptvsruzpn.supabase.co";
const char* SUPABASE_ANON_KEY = "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6ImRwbXRrb3ZqZHpvcHR2c3J1enBuIiwicm9sZSI6ImFub24iLCJpYXQiOjE3OTcyNjc1OTMsImV4cCI6MjExMjg0MzU5M30.mNd6N7ygFXY4ZiUgVY2NF38yBe8pI0pIAsjbuCduwG8";
const char* TABLE             = "mesures_son_cri";
#define UTILISER_UPSERT 0

// --- 2. WI-FI (Portail de configuration au premier demarrage) ---
const char* PORTAIL_NOM  = "CRI-SON-Config";
const char* PORTAIL_MDP  = "cri12345";

// --- 3. BROCHES DU MONTAGE (KY-037 SUR VIN 5V ET A0 -> D34) ---
const int PIN_MICRO  = 34;
const int PIN_SDA    = 26;
const int PIN_SCL    = 27;
const int PIN_BOUTON = 0;

// --- 4. REGLAGES ACOUSTIQUES HAUTE PRECISION ---
const float DB_AMBIANT_REF   = 40.0f;  // Niveau de reference au calme (40 dB)
const float GAIN_DEFAUT      = 9.5f;   // Gain calibre (plus grand = plus sensible)
float       GAIN_MICRO       = GAIN_DEFAUT;
const float SEUIL_VOIX_DB    = 53.0f;  // Seuil affichage "VOIX" (statut ACTIF en BD)
const float SEUIL_ALERTE_DB  = 70.0f;  // Seuil declenchement alerte sonore
const float DB_VU_MAX        = 78.0f;  // Niveau qui remplit 100 % du VU-metre (16 cases)

// --- 5. SYNCHRONISATION HORAIRE NTP (DAKAR = UTC+0) ---
const char* NTP_SERVER     = "pool.ntp.org";
const long  GMT_OFFSET_SEC = 0;
const int   DAYLIGHT_SEC   = 0;

// --- 6. PAGES DU DASHBOARD LCD (8 ECRANS) ---
#define P_LIVE      0
#define P_TENDANCE  1
#define P_STATS     2
#define P_ANOMALIE  3
#define P_ACTIVITE  4
#define P_SANTE     5
#define P_CLOUD     6
#define P_SYSTEME   7
#define NB_PAGES    8

// ---------------------------------------------------------------------------
LiquidCrystal_I2C* lcd = nullptr;
Preferences prefs;

struct MesureSupabase {
  unsigned long temps_s;
  char date[12];
  char heure[10];
  float son_db;
  char statut[12];
};

const uint32_t TAILLE_TAMPON = 600;     // 600 x 2 s = 20 minutes de memoire tampon
MesureSupabase tampon[TAILLE_TAMPON];
volatile uint32_t idxEcriture      = 0;
volatile uint32_t idxLecture       = 0;
volatile bool     envoiEnCours     = false;
volatile uint32_t nbEnvoyes        = 0;
volatile uint32_t nbPerdus         = 0;
volatile unsigned long dernierEnvoiOkMs = 0;
volatile int           dernierCodeHttp  = 0;
volatile unsigned long dernierTempsHttp = 0;

// Variables acoustiques optimisees 5V / 3.3V
double rmsRepos       = 0.0;
double creteRepos     = 0.0;
double rmsActuel      = 0.0;
double creteActuelle  = 0.0;
double signalNet      = 0.0;
double dcMoyenne      = 3800.0;
double dcRepos        = 3800.0;
bool   mode5V         = true;

float  dbAffiche      = DB_AMBIANT_REF;
float  dbVisuel       = DB_AMBIANT_REF;
int    peakPixels     = 0;
unsigned long dernierLcdLiveMs    = 0;
unsigned long dernierClignotement = 0;
bool   etatClignote   = false;

// Horodatage et creneaux de 2 secondes
bool   tempsInit      = false;
time_t epochDepart    = 0;
time_t dernierSlot    = 0;
double energieSlot    = 0.0;
int    nSlot          = 0;
float  dbMaxSlot      = DB_AMBIANT_REF;
unsigned long dernierEssaiNtp = 0;

// Historique graphique (16 barres = 32 s) & statistiques (30 barres = 1 min)
const int N_HIST = 16;
float    histDb[N_HIST];

const int N_RING = 30;
float    ringDb[N_RING];
int      ringN = 0, ringIdx = 0;
uint32_t cCalme = 0, cActif = 0, cAlerte = 0, nbEvenementsAlerte = 0;
bool     alertePrecedente = false;
float    recordDb = DB_AMBIANT_REF;
float    refMean = DB_AMBIANT_REF, refVar = 4.0f;
uint32_t nSlotsTotal = 0;
float    ecartDb = 0.0f;
bool     ecartAnormal = false;

// Navigation dashboard
int page = P_LIVE;
unsigned long debutPage = 0, tenirJusque = 0, dernierTexte = 0;

// --- Caracteres graphiques personnalises (5x8 pixels) ---
byte barH1[8] = {0b10000, 0b10000, 0b10000, 0b10000, 0b10000, 0b10000, 0b10000, 0b10000};
byte barH2[8] = {0b11000, 0b11000, 0b11000, 0b11000, 0b11000, 0b11000, 0b11000, 0b11000};
byte barH3[8] = {0b11100, 0b11100, 0b11100, 0b11100, 0b11100, 0b11100, 0b11100, 0b11100};
byte barH4[8] = {0b11110, 0b11110, 0b11110, 0b11110, 0b11110, 0b11110, 0b11110, 0b11110};
byte barH5[8] = {0b11111, 0b11111, 0b11111, 0b11111, 0b11111, 0b11111, 0b11111, 0b11111};

byte barV1[8] = {0b00000, 0b00000, 0b00000, 0b00000, 0b00000, 0b00000, 0b00000, 0b11111};
byte barV2[8] = {0b00000, 0b00000, 0b00000, 0b00000, 0b00000, 0b00000, 0b11111, 0b11111};
byte barV3[8] = {0b00000, 0b00000, 0b00000, 0b00000, 0b00000, 0b11111, 0b11111, 0b11111};
byte barV4[8] = {0b00000, 0b00000, 0b00000, 0b00000, 0b11111, 0b11111, 0b11111, 0b11111};
byte barV5[8] = {0b00000, 0b00000, 0b00000, 0b11111, 0b11111, 0b11111, 0b11111, 0b11111};
byte barV6[8] = {0b00000, 0b00000, 0b11111, 0b11111, 0b11111, 0b11111, 0b11111, 0b11111};
byte barV7[8] = {0b00000, 0b11111, 0b11111, 0b11111, 0b11111, 0b11111, 0b11111, 0b11111};
byte barV8[8] = {0b11111, 0b11111, 0b11111, 0b11111, 0b11111, 0b11111, 0b11111, 0b11111};

byte speakerCalme[8] = {0b00010, 0b00110, 0b11110, 0b11110, 0b11110, 0b00110, 0b00010, 0b00000};
byte speakerOndes[8] = {0b00010, 0b00110, 0b11111, 0b11110, 0b11111, 0b00110, 0b00010, 0b00000};
byte iconeAlerte[8]  = {0b00100, 0b01110, 0b01010, 0b11011, 0b11011, 0b11111, 0b11011, 0b11111};

void changerPage(int p);

uint8_t detecterAdresseI2C() {
  Wire.beginTransmission(0x27);
  if (Wire.endTransmission() == 0) return 0x27;
  Wire.beginTransmission(0x3F);
  if (Wire.endTransmission() == 0) return 0x3F;
  return 0x27;
}

void ligneLCD(uint8_t row, const char* fmt, ...) {
  char tmp[64];
  va_list ap;
  va_start(ap, fmt);
  vsnprintf(tmp, sizeof(tmp), fmt, ap);
  va_end(ap);
  char out[17];
  snprintf(out, sizeof(out), "%-16.16s", tmp);
  lcd->setCursor(0, row);
  lcd->print(out);
}

// ---------------------------------------------------------------------------
// 1. ACQUISITION RAPIDE OPTIMISEE 5V (256 POINTS EN ~18 ms)
// En alimentation 5V, la ligne de base DC se situe pres du haut de l'ADC
// (3400 - 4095). La demi-onde descendante (moyenne - val) reste intacte
// meme si les cretes hautes touchent 4095.
// ---------------------------------------------------------------------------
void mesurerAudio() {
  const int N = 256;
  static uint16_t echantillons[N];
  long somme = 0;

  for (int i = 0; i < N; i++) {
    uint16_t val = analogRead(PIN_MICRO);
    echantillons[i] = val;
    somme += val;
    delayMicroseconds(65);
  }

  double moyenne = (double)somme / N;
  dcMoyenne = moyenne;
  mode5V = (dcMoyenne > 3300.0 || dcRepos > 3300.0);

  double sommeCarres = 0.0;
  double sommeCarresDesc = 0.0;
  double max1 = 0.0, max2 = 0.0;

  for (int i = 0; i < N; i++) {
    double v = (double)echantillons[i];
    double diff = v - moyenne;
    sommeCarres += diff * diff;

    // Demi-onde descendante (non ecretee en mode 5V)
    double desc = (moyenne > v) ? (moyenne - v) : 0.0;
    sommeCarresDesc += desc * desc;

    double e = mode5V ? desc : fabs(diff);
    if (e > max1) {
      max2 = max1;
      max1 = e;
    } else if (e > max2) {
      max2 = e;
    }
  }

  double rmsSym  = sqrt(sommeCarres / N);
  double rmsDesc = sqrt(sommeCarresDesc / N) * 1.41421356; // x sqrt(2) pour energie complete

  rmsActuel     = mode5V ? fmax(rmsSym, rmsDesc) : rmsSym;
  creteActuelle = max2;
}

// Conversion directe et precise en dB avec adaptation automatique 5V / 3.3V
float calculerDecibels(double rmsMesure, double creteMesure) {
  double diffCarre  = (rmsMesure * rmsMesure) - (rmsRepos * rmsRepos);
  double rmsUtile   = (diffCarre > 0.0) ? sqrt(diffCarre) : 0.0;
  double creteUtile = (creteMesure > creteRepos) ? (creteMesure - creteRepos) : 0.0;

  signalNet = rmsUtile + (mode5V ? 0.25 : 0.30) * creteUtile;

  // Sur 5V, l'amplitude brute ADC est ~4x plus grande que sur 3.3V :
  // on met a l'echelle automatiquement pour que GAIN_MICRO = 9.5 reste ideal.
  double seuilBruit = mode5V ? 0.45 : 0.12;
  double facteur5V  = mode5V ? 0.14 : 1.00;

  if (signalNet <= seuilBruit) {
    return DB_AMBIANT_REF;
  }

  double effGain = (double)GAIN_MICRO * facteur5V;
  float db = DB_AMBIANT_REF + 22.0f * log10f(1.0f + (float)(((signalNet - seuilBruit) * effGain) / 10.0));
  if (db > 95.0f) db = 95.0f;
  return db;
}

// Calibrage du silence de la salle sur ~1,2 s (32 fenetres rapides)
void calibrerSilenceSalle() {
  lcd->clear();
  lcd->backlight();
  lcd->createChar(4, barH5);
  ligneLCD(0, "CALIBRAGE SALLE ");

  double vRms[32];
  double vCrete[32];
  double cumulDc = 0.0;

  for (int col = 0; col < 16; col++) {
    mesurerAudio();
    vRms[col * 2]   = rmsActuel;
    vCrete[col * 2] = creteActuelle;
    cumulDc += dcMoyenne;

    mesurerAudio();
    vRms[col * 2 + 1]   = rmsActuel;
    vCrete[col * 2 + 1] = creteActuelle;
    cumulDc += dcMoyenne;

    lcd->setCursor(col, 1);
    lcd->write((uint8_t)4);
  }

  dcRepos = cumulDc / 32.0;
  mode5V  = (dcRepos > 3300.0);

  // Conserve la moitie la plus calme des 32 fenetres
  for (int i = 0; i < 31; i++) {
    for (int j = i + 1; j < 32; j++) {
      if (vRms[j] < vRms[i]) { double t = vRms[i]; vRms[i] = vRms[j]; vRms[j] = t; }
      if (vCrete[j] < vCrete[i]) { double t = vCrete[i]; vCrete[i] = vCrete[j]; vCrete[j] = t; }
    }
  }

  double sR = 0.0, sC = 0.0;
  for (int i = 0; i < 16; i++) {
    sR += vRms[i];
    sC += vCrete[i];
  }
  rmsRepos   = sR / 16.0;
  creteRepos = sC / 16.0;

  dbAffiche   = DB_AMBIANT_REF;
  dbVisuel    = DB_AMBIANT_REF;
  peakPixels  = 0;
  energieSlot = 0.0;
  nSlot       = 0;
  dbMaxSlot   = DB_AMBIANT_REF;

  Serial.printf("[CALIBRAGE] Mode=%s | DC_repos=%.0f/4095 | RMS_repos=%.2f | Crete_repos=%.2f | Gain=%.1f\n",
                mode5V ? "5V(VIN)" : "3.3V", dcRepos, rmsRepos, creteRepos, GAIN_MICRO);
  if (dcRepos >= 4092.0) {
    Serial.println("[CONSEIL] DC=4095 au plafond : tournez la vis bleue du micro 2 tours vers la gauche pour liberer encore plus de finesse sur les petits sons.");
  }
  delay(150);
}

// ---------------------------------------------------------------------------
// 2. ETATS DE SANTE CORRIGES (PAS DE FAUX "MIC KO" EN ALIMENTATION 5V)
// ---------------------------------------------------------------------------
bool microEstOK() {
  // Sur 5V, DC se situe naturellement entre 3400 et 4095 : c'est normal !
  // Le micro n'est KO que si A0 est debranche ou court-circuite a 0V (DC <= 15).
  return (dcMoyenne > 15.0);
}

bool wifiEstOK() {
  return (WiFi.status() == WL_CONNECTED);
}

int etatNtp() {
  if (tempsInit) return 1;
  return wifiEstOK() ? 0 : -1;
}

int etatBaseDonnees() {
  if (!wifiEstOK()) return -1;
  if (dernierCodeHttp >= 200 && dernierCodeHttp < 300) {
    uint32_t attente = idxEcriture - idxLecture;
    if ((millis() - dernierEnvoiOkMs < 60000UL) || attente < 4) return 1;
    return -1;
  }
  if (dernierCodeHttp == 0 || envoiEnCours) return 0;
  return -1;
}

// ---------------------------------------------------------------------------
// 3. HISTORIQUE GRAPHIQUE, STATISTIQUES & DETECTION D'ANOMALIE
// ---------------------------------------------------------------------------
void majStatsSlot(float dbSlot, float dbMax, const char* statut) {
  for (int i = 0; i < N_HIST - 1; i++) {
    histDb[i] = histDb[i + 1];
  }
  histDb[N_HIST - 1] = dbSlot;

  ringDb[ringIdx] = dbSlot;
  ringIdx = (ringIdx + 1) % N_RING;
  if (ringN < N_RING) ringN++;
  if (dbMax > recordDb) recordDb = dbMax;

  bool al = (strcmp(statut, "ALERTE") == 0);
  if (al) {
    cAlerte++;
    if (!alertePrecedente) nbEvenementsAlerte++;
  } else if (strcmp(statut, "ACTIF") == 0) {
    cActif++;
  } else {
    cCalme++;
  }
  alertePrecedente = al;

  if (nSlotsTotal == 0) {
    refMean = dbSlot;
    refVar  = 4.0f;
    ecartDb = 0.0f;
  } else {
    float sd = sqrtf(refVar);
    if (sd < 1.5f) sd = 1.5f;
    float d = dbSlot - refMean;
    ecartDb = d;
    ecartAnormal = (nSlotsTotal >= 90) && (fabsf(d) >= 6.0f) && (fabsf(d) > 3.0f * sd);
    float a = 1.0f / 300.0f;
    if (ecartAnormal) a /= 10.0f;
    refMean += a * d;
    refVar = (1.0f - a) * (refVar + a * d * d);
  }
  nSlotsTotal++;
}

// ---------------------------------------------------------------------------
// 4. ENVOI ASYNCHRONE VERS SUPABASE (COEUR 0, PAR LOTS DE 2 A 20 LIGNES)
// ---------------------------------------------------------------------------
void tacheEnvoi(void* parameter) {
  WiFiClientSecure client;
  client.setInsecure();
  static char json[3000];

  for (;;) {
    uint32_t dispo = idxEcriture - idxLecture;

    if (dispo >= 2 && WiFi.status() == WL_CONNECTED) {
      uint32_t nb = (dispo > 20) ? 20 : dispo;
      size_t pos = 0;
      pos += snprintf(json + pos, sizeof(json) - pos, "[");

      for (uint32_t k = 0; k < nb; k++) {
        const MesureSupabase& m = tampon[(idxLecture + k) % TAILLE_TAMPON];
        pos += snprintf(json + pos, sizeof(json) - pos,
          "%s{\"temps_s\":%lu,\"date\":\"%s\",\"heure\":\"%s\",\"son_db\":%.1f,\"statut\":\"%s\"}",
          (k ? "," : ""), m.temps_s, m.date, m.heure, m.son_db, m.statut);
      }
      pos += snprintf(json + pos, sizeof(json) - pos, "]");

      envoiEnCours = true;
      HTTPClient http;
      String endpoint = String(SUPABASE_URL) + "/rest/v1/" + TABLE;
#if UTILISER_UPSERT
      endpoint += "?on_conflict=date,heure";
#endif

      bool ok = false;
      unsigned long t0 = millis();
      int code = -1;
      if (http.begin(client, endpoint)) {
        http.setTimeout(8000);
        http.addHeader("Content-Type", "application/json");
        http.addHeader("apikey", SUPABASE_ANON_KEY);
        http.addHeader("Authorization", String("Bearer ") + SUPABASE_ANON_KEY);
#if UTILISER_UPSERT
        http.addHeader("Prefer", "return=minimal,resolution=merge-duplicates");
#else
        http.addHeader("Prefer", "return=minimal");
#endif
        code = http.POST((uint8_t*)json, pos);
        if (code >= 200 && code < 300) {
          ok = true;
          Serial.printf("[SUPABASE OK] %lu lignes envoyees (HTTP %d)\n", (unsigned long)nb, code);
        } else {
          Serial.printf("[SUPABASE KO %d] %s\n", code, http.errorToString(code).c_str());
        }
        http.end();
      }
      dernierCodeHttp  = code;
      dernierTempsHttp = millis() - t0;
      envoiEnCours     = false;

      if (ok) {
        idxLecture += nb;
        nbEnvoyes  += nb;
        dernierEnvoiOkMs = millis();
      } else {
        vTaskDelay(4000 / portTICK_PERIOD_MS);
      }
    } else if (WiFi.status() != WL_CONNECTED) {
      WiFi.reconnect();
      vTaskDelay(5000 / portTICK_PERIOD_MS);
    }

    vTaskDelay(500 / portTICK_PERIOD_MS);
  }
}

// ---------------------------------------------------------------------------
// 5. COMMANDES MONITEUR SERIE (115200 BAUDS, ASCII PUR)
// ---------------------------------------------------------------------------
void gererSerie() {
  if (!Serial.available()) return;
  String ligne = Serial.readStringUntil('\n');
  ligne.trim();
  if (ligne.length() == 0) return;

  char cmd = ligne.charAt(0);
  String arg = ligne.substring(1);
  arg.trim();

  if (cmd == 'c') {
    calibrerSilenceSalle();
    changerPage(P_LIVE);
  } else if (cmd == 'g' || cmd == 's') {
    float g = arg.toFloat();
    if (g >= 1.0f && g <= 30.0f) {
      GAIN_MICRO = g;
      prefs.putFloat("gain_v5", GAIN_MICRO);
      Serial.printf("[GAIN] GAIN_MICRO = %.1f (plus grand = plus sensible)\n", GAIN_MICRO);
    } else {
      Serial.println("[GAIN] Choisir entre 1.0 et 30.0 (defaut 9.5 ; ex: g 12)");
    }
  } else if (cmd == 'x') {
    GAIN_MICRO = GAIN_DEFAUT;
    prefs.remove("gain_v5");
    Serial.printf("[GAIN] Gain remis par defaut : %.1f\n", GAIN_MICRO);
  } else if (cmd == 'r') {
    int edb = etatBaseDonnees();
    Serial.printf("[SON] Salle=%.1f dB | Mode=%s | SignalNet=%.2f | RMS=%.2f (repos %.2f) | Crete=%.1f (repos %.1f) | Gain=%.1f\n",
                  dbAffiche, mode5V ? "5V" : "3.3V", signalNet, rmsActuel, rmsRepos, creteActuelle, creteRepos, GAIN_MICRO);
    Serial.printf("[SANTE] Mic=%s (DC=%.0f/4095) | WiFi=%s | NTP=%s | DB=%s (HTTP %d, %lu ms)\n",
                  microEstOK() ? "OK" : "KO", dcMoyenne,
                  wifiEstOK() ? "OK" : "KO",
                  (etatNtp() == 1) ? "OK" : ((etatNtp() == 0) ? ".." : "KO"),
                  (edb == 1) ? "OK" : ((edb == 0) ? ".." : "KO"),
                  (int)dernierCodeHttp, (unsigned long)dernierTempsHttp);
    Serial.printf("[FILE] Envoyes=%lu | En_attente=%lu | Perdus=%lu\n",
                  (unsigned long)nbEnvoyes, (unsigned long)(idxEcriture - idxLecture), (unsigned long)nbPerdus);
  } else if (cmd == 'n') {
    changerPage((page + 1) % NB_PAGES);
    tenirJusque = millis() + 20000UL;
  } else if (cmd == 'w') {
    WiFiManager wm;
    wm.resetSettings();
    Serial.println("[WIFI] Reglages effaces, redemarrage...");
    delay(500);
    ESP.restart();
  }
}

// ---------------------------------------------------------------------------
// 6. AFFICHAGE LCD DASHBOARD (8 ECRANS INTERACTIFS)
// ---------------------------------------------------------------------------
void afficherVuMetre(float niveauDb) {
  int dbDixiemes = constrain((int)(niveauDb * 10.0f), (int)(DB_AMBIANT_REF * 10.0f), (int)(DB_VU_MAX * 10.0f));
  int totalPixels = map(dbDixiemes, (int)(DB_AMBIANT_REF * 10.0f), (int)(DB_VU_MAX * 10.0f), 0, 80);

  if (totalPixels >= peakPixels) {
    peakPixels = totalPixels;
  } else if (peakPixels > 0) {
    peakPixels -= 2;
    if (peakPixels < 0) peakPixels = 0;
  }

  lcd->setCursor(0, 1);
  for (int col = 0; col < 16; col++) {
    int debutCellule = col * 5;
    int remplissage = constrain(totalPixels - debutCellule, 0, 5);

    if (remplissage > 0) {
      lcd->write((uint8_t)(remplissage - 1));
    } else if (peakPixels > 0 && peakPixels >= debutCellule && peakPixels < debutCellule + 5) {
      lcd->write((uint8_t)0);
    } else {
      lcd->print(" ");
    }
  }
}

void chargerCarsLive() {
  lcd->createChar(0, barH1);
  lcd->createChar(1, barH2);
  lcd->createChar(2, barH3);
  lcd->createChar(3, barH4);
  lcd->createChar(4, barH5);
  lcd->createChar(5, speakerCalme);
  lcd->createChar(6, speakerOndes);
  lcd->createChar(7, iconeAlerte);
}

void chargerCarsHistogramme() {
  lcd->createChar(0, barV1);
  lcd->createChar(1, barV2);
  lcd->createChar(2, barV3);
  lcd->createChar(3, barV4);
  lcd->createChar(4, barV5);
  lcd->createChar(5, barV6);
  lcd->createChar(6, barV7);
  lcd->createChar(7, barV8);
}

void changerPage(int p) {
  page = p;
  debutPage = millis();
  dernierTexte = 0;
  lcd->clear();
  if (p == P_LIVE) chargerCarsLive();
  else if (p == P_TENDANCE) chargerCarsHistogramme();
}

// Page 0 : LIVE -> [Icone] 58.4dB [*] VOIX + VU-metre 80 px
void dessinerLive(bool alerte) {
  lcd->setCursor(0, 0);
  if (alerte) {
    lcd->write(etatClignote ? (uint8_t)7 : (uint8_t)6);
  } else if (dbVisuel > 44.0f) {
    lcd->write((uint8_t)6);
  } else {
    lcd->write((uint8_t)5);
  }

  lcd->print(" ");
  if (dbAffiche < 10.0f) lcd->print(" ");
  lcd->print(dbAffiche, 1);
  lcd->print("dB");

  lcd->setCursor(9, 0);
  if (envoiEnCours) lcd->print('*');
  else if (!wifiEstOK()) lcd->print(etatClignote ? '!' : ' ');
  else lcd->print(' ');

  lcd->setCursor(10, 0);
  if (!microEstOK()) {
    lcd->print("MIC KO");
  } else if (alerte) {
    lcd->print(etatClignote ? "ALERTE" : "FORT! ");
  } else if (dbAffiche >= SEUIL_VOIX_DB) {
    lcd->print("VOIX  ");
  } else {
    lcd->print("CALME ");
  }

  afficherVuMetre(dbVisuel);
}

void dessinerTexte(int p) {
  switch (p) {
    case P_TENDANCE: {
      float maxH = DB_AMBIANT_REF;
      for (int i = 0; i < N_HIST; i++) {
        if (histDb[i] > maxH) maxH = histDb[i];
      }
      ligneLCD(0, "Trend32s Pic%3.0fdB", maxH);
      lcd->setCursor(0, 1);
      for (int col = 0; col < N_HIST; col++) {
        float v = histDb[col];
        if (v <= DB_AMBIANT_REF + 0.5f) {
          lcd->write((uint8_t)0);
        } else {
          int niveau = constrain((int)roundf((v - DB_AMBIANT_REF) / (DB_VU_MAX - DB_AMBIANT_REF) * 7.0f), 1, 7);
          lcd->write((uint8_t)niveau);
        }
      }
      break;
    }

    case P_STATS: {
      if (ringN == 0) {
        ligneLCD(0, "Stats 1 minute");
        ligneLCD(1, "collecte...");
        break;
      }
      float mn = 999.0f, mx = 0.0f, sm = 0.0f;
      for (int i = 0; i < ringN; i++) {
        float v = ringDb[i];
        if (v < mn) mn = v;
        if (v > mx) mx = v;
        sm += v;
      }
      ligneLCD(0, "Moy%4.1f Max%4.1f", sm / ringN, mx);
      ligneLCD(1, "Min%4.1f Rec%4.1f", mn, recordDb);
      break;
    }

    case P_ANOMALIE: {
      ligneLCD(0, "Base%3.0fdB Now%3.0f", refMean, dbAffiche);
      const char* etat = (nSlotsTotal < 90) ? "APPRENT" : (ecartAnormal ? "ANOMAL!" : "NORMAL ");
      ligneLCD(1, "Ecart %+3.0fdB %s", ecartDb, etat);
      break;
    }

    case P_ACTIVITE: {
      uint32_t tot = cCalme + cActif + cAlerte;
      if (tot == 0) tot = 1;
      ligneLCD(0, "Calm%3d%% Voix%2d%%", (int)(100UL * cCalme / tot), (int)(100UL * cActif / tot));
      ligneLCD(1, "Alrt%3d%% Inc:%3lu", (int)(100UL * cAlerte / tot), (unsigned long)nbEvenementsAlerte);
      break;
    }

    case P_SANTE: {
      char r0[17], r1[17];
      memset(r0, ' ', 16); r0[16] = 0;
      memset(r1, ' ', 16); r1[16] = 0;
      memcpy(r0 + 0,  "Mic",  3);
      memcpy(r0 + 4,  "WiFi", 4);
      memcpy(r0 + 9,  "NTP",  3);
      memcpy(r0 + 13, "DB",   2);

      int entp = etatNtp();
      int edb  = etatBaseDonnees();
      const char* sm = microEstOK() ? "OK" : "KO";
      const char* sw = wifiEstOK()  ? "OK" : "KO";
      const char* sn = (entp == 1) ? "OK" : ((entp == 0) ? ".." : "KO");
      const char* sd = (edb == 1)  ? "OK" : ((edb == 0)  ? ".." : "KO");

      memcpy(r1 + 0,  sm, 2);
      memcpy(r1 + 4,  sw, 2);
      memcpy(r1 + 9,  sn, 2);
      memcpy(r1 + 13, sd, 2);
      lcd->setCursor(0, 0); lcd->print(r0);
      lcd->setCursor(0, 1); lcd->print(r1);
      break;
    }

    case P_CLOUD: {
      int edb = etatBaseDonnees();
      const char* sdb = (edb == 1) ? "OK" : ((edb == 0) ? ".." : "KO");
      ligneLCD(0, "BD %-2s %3d %4lums", sdb, (int)dernierCodeHttp, (unsigned long)dernierTempsHttp);
      ligneLCD(1, "Env:%-5lu Att:%2lu", (unsigned long)nbEnvoyes, (unsigned long)(idxEcriture - idxLecture));
      break;
    }

    case P_SYSTEME: {
      time_t now;
      time(&now);
      int q = wifiEstOK() ? constrain(2 * (WiFi.RSSI() + 100), 0, 100) : 0;
      if (now > 1700000000) {
        struct tm t;
        gmtime_r(&now, &t);
        ligneLCD(0, "%02d:%02d:%02d WiF%3d%%", t.tm_hour, t.tm_min, t.tm_sec, q);
      } else {
        ligneLCD(0, "Sync NTP WiF%3d%%", q);
      }
      ligneLCD(1, "Gain:%4.1f %s", GAIN_MICRO, mode5V ? "5V " : "3V3");
      break;
    }
  }
}

unsigned long dureePage(int p) {
  return (p == P_LIVE) ? 9000UL : 3200UL;
}

// ---------------------------------------------------------------------------
void setup() {
  Serial.begin(115200);
  Serial.setTimeout(50);
  pinMode(PIN_BOUTON, INPUT_PULLUP);

  analogReadResolution(12);
  analogSetPinAttenuation(PIN_MICRO, ADC_11db);
  Wire.begin(PIN_SDA, PIN_SCL);

  uint8_t adresse = detecterAdresseI2C();
  lcd = new LiquidCrystal_I2C(adresse, 16, 2);
  lcd->init();
  lcd->backlight();

  for (int i = 0; i < N_HIST; i++) histDb[i] = DB_AMBIANT_REF;

  prefs.begin("capteur", false);
  GAIN_MICRO = prefs.getFloat("gain_v5", GAIN_DEFAUT);

  // 1. Calibrage du silence de la salle AVANT le Wi-Fi
  calibrerSilenceSalle();

  // 2. Connexion Wi-Fi
  lcd->clear();
  ligneLCD(0, "CRI-SON SERVEUR ");
  ligneLCD(1, "Connexion WiFi..");

  WiFiManager wm;
  wm.setConfigPortalTimeout(0);
  wm.setAPCallback([](WiFiManager*) {
    lcd->clear();
    ligneLCD(0, "WiFi:CRI-SON-Cfg");
    ligneLCD(1, "192.168.4.1");
  });
  bool connecte = wm.autoConnect(PORTAIL_NOM, PORTAIL_MDP);
  WiFi.setAutoReconnect(true);

  // 3. Synchronisation heure internet (NTP)
  lcd->clear();
  ligneLCD(0, connecte ? "WiFi OK" : "WiFi KO");
  ligneLCD(1, "Synchro heure...");
  configTime(GMT_OFFSET_SEC, DAYLIGHT_SEC, NTP_SERVER, "time.nist.gov");
  dernierEssaiNtp = millis();

  struct tm ti;
  int essais = 0;
  while (!getLocalTime(&ti, 500) && essais < 20) essais++;

  // 4. Demarrage de la tache Supabase sur le coeur 0
  xTaskCreatePinnedToCore(tacheEnvoi, "EnvoiSupabase", 12288, NULL, 1, NULL, 0);

  Serial.println("Pret. Commandes : c (calibrer), g <val> (gain, defaut 9.5), x (reset), r (diagnostic), n (page), w (WiFi).");
  changerPage(P_LIVE);
}

void loop() {
  // 1. Acquisition rapide (~18 ms) et calcul des dB optimise 5V
  mesurerAudio();
  float dbInstantane = calculerDecibels(rmsActuel, creteActuelle);

  if (dbInstantane >= dbAffiche) {
    dbAffiche = (0.30f * dbAffiche) + (0.70f * dbInstantane);
  } else {
    dbAffiche = (0.60f * dbAffiche) + (0.40f * dbInstantane);
  }

  if (dbInstantane >= dbVisuel) {
    dbVisuel = (0.15f * dbVisuel) + (0.85f * dbInstantane);
  } else {
    dbVisuel = (0.55f * dbVisuel) + (0.45f * dbInstantane);
  }

  // Accumulation pour les creneaux de 2 secondes Supabase
  energieSlot += signalNet * signalNet;
  nSlot++;
  if (dbInstantane > dbMaxSlot) dbMaxSlot = dbInstantane;

  bool alerte = (dbAffiche >= SEUIL_ALERTE_DB);

  gererSerie();

  // Bouton BOOT : appui court = page suivante, appui 2 s = recalibrage silence
  {
    static int etatPrec = HIGH;
    static unsigned long tAppui = 0;
    static bool longFait = false;
    int etat = digitalRead(PIN_BOUTON);
    if (etat == LOW && etatPrec == HIGH) { tAppui = millis(); longFait = false; }
    if (etat == LOW && !longFait && millis() - tAppui > 2000) {
      longFait = true;
      calibrerSilenceSalle();
      changerPage(P_LIVE);
      return;
    }
    if (etat == HIGH && etatPrec == LOW && !longFait && millis() - tAppui > 40) {
      changerPage((page + 1) % NB_PAGES);
      tenirJusque = millis() + 20000UL;
    }
    etatPrec = etat;
  }

  // 2. Enregistrement toutes les 2 secondes PAIRES (:00, :02, :04...) vers Supabase
  time_t maintenant;
  time(&maintenant);
  if (maintenant <= 1700000000 && wifiEstOK() && (millis() - dernierEssaiNtp > 15000UL)) {
    configTime(GMT_OFFSET_SEC, DAYLIGHT_SEC, NTP_SERVER, "time.nist.gov");
    dernierEssaiNtp = millis();
  }

  if (maintenant > 1700000000) {
    time_t slot = (maintenant / 2) * 2;

    if (!tempsInit) {
      epochDepart = slot;
      dernierSlot = slot;
      energieSlot = 0.0; nSlot = 0; dbMaxSlot = DB_AMBIANT_REF;
      tempsInit = true;
    } else if (slot > dernierSlot && nSlot > 0) {
      double sigSlot = sqrt(energieSlot / nSlot);
      double seuilBruit = mode5V ? 0.45 : 0.12;
      double facteur5V  = mode5V ? 0.14 : 1.00;
      float dbSlot = DB_AMBIANT_REF;
      if (sigSlot > seuilBruit) {
        double effGain = (double)GAIN_MICRO * facteur5V;
        dbSlot = DB_AMBIANT_REF + 22.0f * log10f(1.0f + (float)(((sigSlot - seuilBruit) * effGain) / 10.0));
        if (dbSlot > 95.0f) dbSlot = 95.0f;
      }
      dbSlot = roundf(dbSlot * 10.0f) / 10.0f;

      const char* st = (dbMaxSlot >= SEUIL_ALERTE_DB) ? "ALERTE" : (dbMaxSlot >= SEUIL_VOIX_DB) ? "ACTIF" : "CALME";

      uint32_t plein = idxEcriture - idxLecture;
      if (plein < TAILLE_TAMPON) {
        MesureSupabase& m = tampon[idxEcriture % TAILLE_TAMPON];
        struct tm info;
        gmtime_r(&dernierSlot, &info);
        m.temps_s = (unsigned long)(dernierSlot - epochDepart);
        snprintf(m.date,  sizeof(m.date),  "%04d-%02d-%02d", info.tm_year + 1900, info.tm_mon + 1, info.tm_mday);
        snprintf(m.heure, sizeof(m.heure), "%02d:%02d:%02d", info.tm_hour, info.tm_min, info.tm_sec);
        m.son_db = dbSlot;
        strcpy(m.statut, st);
        idxEcriture++;
      } else {
        nbPerdus++;
      }

      majStatsSlot(dbSlot, dbMaxSlot, st);

      dernierSlot = slot;
      energieSlot = 0.0; nSlot = 0; dbMaxSlot = DB_AMBIANT_REF;
    }
  }

  // 3. Mise a jour cadencee du dashboard LCD (75 ms)
  if (millis() - dernierClignotement > 220) {
    dernierClignotement = millis();
    etatClignote = !etatClignote;
  }

  if (alerte) {
    if (page != P_LIVE) changerPage(P_LIVE);
    lcd->backlight();
  }

  if (!alerte && millis() > tenirJusque && millis() - debutPage > dureePage(page)) {
    changerPage((page + 1) % NB_PAGES);
  }

  if (page == P_LIVE) {
    if (millis() - dernierLcdLiveMs >= 75UL) {
      dernierLcdLiveMs = millis();
      dessinerLive(alerte);
    }
  } else if (millis() - dernierTexte > 350UL) {
    dernierTexte = millis();
    dessinerTexte(page);
  }
}