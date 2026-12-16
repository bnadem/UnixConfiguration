#!/bin/bash
# =====================================================================
# notfall-aus.sh  –  zurueck zum Normalbetrieb
#                    Passbolt auf der VM aus, Replikation laeuft wieder
#
# Wo:     auf der VM, im Ordner ~/passbolt-standby
# Aufruf: ./notfall-aus.sh
#
# Was passiert:
#   1. Passbolt auf der VM stoppen
#   2. Warten, bis DNS bzw. hosts-Datei zurueckgestellt ist
#   3. DB neu starten -> Schreibschutz (--read-only=1) wieder aktiv
#   4. Replikation fortsetzen (START SLAVE, ueber GTID)
#   5. Pruefen, ob alles laeuft
# =====================================================================
set -u

PRIMARY="192.168.19.133"
DOMAIN="tresor.reo-it.de"

cd "$(dirname "$0")" || exit 1

rot()   { echo -e "\e[31m$*\e[0m"; }
gruen() { echo -e "\e[32m$*\e[0m"; }
gelb()  { echo -e "\e[33m$*\e[0m"; }
abbruch() { rot "ABBRUCH: $*"; exit 1; }

echo "=============================================="
echo "  NOTFALL AUS – zurueck zum Normalbetrieb"
echo "  $(date '+%d.%m.%Y %H:%M')"
echo "=============================================="

grep -q -- '--read-only=1' docker-compose.yml || abbruch "--read-only=1 fehlt in docker-compose.yml – bitte wieder eintragen"

read -r -s -p "Root-Passwort der Datenbank auf der VM: " VPW; echo
db() { docker exec -e MYSQL_PWD="$VPW" passbolt-db mariadb -u root "$@"; }
db -e "SELECT 1" >/dev/null 2>&1 || abbruch "Root-Passwort falsch"

# --- 1. Passbolt auf der VM stoppen -----------------------------------
docker compose stop passbolt >/dev/null 2>&1
gruen "Passbolt auf der VM gestoppt."

# --- 2. DNS / hosts zurueck -------------------------------------------
echo
gelb "Jetzt die Nutzer zurueck zu reo-docker schicken:"
gelb "  echter Notfall: DNS-Eintrag 'tresor' wieder auf reo-docker / NPM"
gelb "  Test:           Zeile aus der hosts-Datei loeschen, ipconfig /flushdns, Browser neu"
gelb "Und pruefen, dass Passbolt auf reo-docker laeuft (dort: docker ps)."
read -r -p "Wenn erledigt: Enter druecken ... " _

if ! timeout 3 bash -c "</dev/tcp/$PRIMARY/3306" 2>/dev/null; then
  abbruch "reo-docker ($PRIMARY:3306) ist nicht erreichbar – erst reo-docker wieder starten"
fi

# --- 3. DB neu starten (Schreibschutz wieder an) ----------------------
docker compose up -d --force-recreate db >/dev/null || abbruch "DB startet nicht"
echo -n "Warte auf Datenbank "
for i in $(seq 1 30); do
  db -e "SELECT 1" >/dev/null 2>&1 && break
  echo -n "."; sleep 2
done
echo
[ "$(db -N -e 'SELECT @@read_only;')" = "1" ] || abbruch "Schreibschutz ist nicht aktiv"
gruen "Datenbank laeuft wieder schreibgeschuetzt."

# --- 4. Replikation fortsetzen ----------------------------------------
db -e "START SLAVE;" 2>/dev/null
echo "Warte 15 Sekunden ..."
sleep 15

# --- 5. Pruefen --------------------------------------------------------
S="$(db -e 'SHOW SLAVE STATUS\G')"
echo "$S" | grep -E "Slave_IO_Running|Slave_SQL_Running:|Seconds_Behind_Master|Using_Gtid|Gtid_IO_Pos|Last_IO_Error|Last_SQL_Error"
echo
echo "Passwoerter auf der VM: $(db -N -e 'SELECT COUNT(*) FROM passbolt.resources;')"
echo "(Mit reo-docker vergleichen:  docker exec -it passbolt-db mariadb -u root -p -e \"SELECT COUNT(*) FROM passbolt.resources;\")"
echo

if echo "$S" | grep -q "Slave_IO_Running: Yes" && echo "$S" | grep -q "Slave_SQL_Running: Yes"; then
  gruen "FERTIG: Normalbetrieb. reo-docker ist aktiv, die VM ist wieder Standby."
else
  rot  "Replikation laeuft NICHT."
  rot  "Wenn im Notbetrieb etwas geaendert wurde: VM neu mit Dump von reo-docker befuellen (README Schritt 4)."
  exit 1
fi
