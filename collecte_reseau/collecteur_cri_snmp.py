import time, csv, re
from datetime import datetime

# Collecteur leger pour le serveur Linux / Hyperviseur du CRI (pas = 20 s)
LOG_AUTH = "/var/log/auth.log"
OUT_LOGS = "logs_systeme.csv"

def compter_echecs_ssh(chemin_log):
    try:
        with open(chemin_log, "r", encoding="utf-8", errors="ignore") as f:
            lignes = f.readlines()[-500:]
        return sum(1 for l in lignes if "Failed password" in l or "Invalid user" in l)
    except FileNotFoundError:
        return 0

t0 = time.time()
with open(OUT_LOGS, "w", newline="") as f:
    writer = csv.writer(f)
    writer.writerow(["temps_s", "horodatage", "ssh_echec_min"])
    while True:
        ts = int(time.time() - t0)
        echecs = compter_echecs_ssh(LOG_AUTH)
        writer.writerow([ts, datetime.now().strftime("%Y-%m-%d %H:%M:%S"), echecs])
        f.flush()
        time.sleep(20)