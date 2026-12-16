#!/bin/bash
# =====================================================================
# notfall-an.sh  –  Passbolt auf der Standby-VM (192.168.19.97) einschalten
#
# Wo:     auf der VM, im Ordner ~/passbolt-standby
# Aufruf: ./notfall-an.sh
#
# Was passiert:
#   1. Pruefen, ob alles da ist (Compose, .env, Zertifikat, Schluessel)
#   2. Replikation ANHALTEN (STOP SLAVE) – Verbindungsdaten bleiben erhalten
#   3. Schreibschutz der DB aufheben (noetig fuer den Login)
#   4. Passbolt starten und pruefen, ob es antwortet
#
# Zurueck zum Normalbetrieb:  ./notfall-aus.sh
# =====================================================================
set -u

PRIMARY="192.168.19.133"
STANDBY="192.168.19.97"
DOMAIN="tresor.reo-it.de"

cd "$(dirname "$0")" || exit 1

rot()   { echo -e "\e[31m$*\e[0m"; }
gruen() { echo -e "\e[32m$*\e[0m"; }
gelb()  { echo -e "\e[33m$*\e[0m"; }
abbruch() { rot "ABBRUCH: $*"; exit 1; }

echo "=============================================="
echo "  NOTFALL AN – Passbolt auf der VM starten"
echo "  $(date '+%d.%m.%Y %H:%M')"
echo "=============================================="

# --- 1. Vorpruefung ---------------------------------------------------
[ -f docker-compose.yml ]        || abbruch "docker-compose.yml fehlt"
[ -f .env ]                      || abbruch ".env fehlt"
[ -f certs/certificate.crt ]     || abbruch "certs/certificate.crt fehlt oder ist ein Ordner"
[ -f certs/certificate.key ]     || abbruch "certs/certificate.key fehlt oder ist ein Ordner"
[ -e gpg/serverkey_private.asc ] || abbruch "gpg/serverkey_private.asc fehlt"
docker ps --format '{{.Names}}' | grep -qx passbolt-db || abbruch "Container passbolt-db laeuft nicht"
gruen "Vorpruefung OK"

# --- Test oder echter Notfall? ----------------------------------------
echo
echo "Warum schaltest du ein?"
echo "  1 = echter Notfall (reo-docker ist ausgefallen)"
echo "  2 = nur Test"
read -r -p "Auswahl (1/2): " MODUS
[ "$MODUS" = "1" ] || [ "$MODUS" = "2" ] || abbruch "bitte 1 oder 2 eingeben"

if [ "$MODUS" = "1" ] && timeout 3 bash -c "</dev/tcp/$PRIMARY/443" 2>/dev/null; then
  gelb "Hinweis: reo-docker ($PRIMARY) antwortet noch auf Port 443."
  read -r -p "Trotzdem Notfall einschalten? (j/n): " A
  [ "$A" = "j" ] || abbruch "abgebrochen"
fi

# --- 2./3. Replikation anhalten, Schreibschutz aufheben -----------------
read -r -s -p "Root-Passwort der Datenbank auf der VM: " VPW; echo
db() { docker exec -e MYSQL_PWD="$VPW" passbolt-db mariadb -u root "$@"; }
db -e "SELECT 1" >/dev/null 2>&1 || abbruch "Root-Passwort falsch"

db -e "STOP SLAVE; SET GLOBAL read_only = 0;" || abbruch "STOP SLAVE / read_only fehlgeschlagen"
gruen "Replikation angehalten, Datenbank beschreibbar."
echo "Stand der Kopie (GTID): $(db -N -e 'SELECT @@gtid_slave_pos;')"

# --- 4. Passbolt starten ----------------------------------------------
docker compose up -d passbolt || abbruch "Passbolt startet nicht – docker logs passbolt ansehen"

echo -n "Warte auf Passbolt "
OK=0
for i in $(seq 1 40); do
  if curl -sk --max-time 3 --resolve "$DOMAIN:443:127.0.0.1" "https://$DOMAIN/healthcheck/status.json" | grep -q "OK"; then
    OK=1; break
  fi
  echo -n "."; sleep 3
done
echo

if [ "$OK" = "1" ]; then
  gruen "Passbolt laeuft auf der VM ($STANDBY)."
else
  rot "Passbolt antwortet nach 2 Minuten nicht. Fehler ansehen mit:  docker logs --tail 50 passbolt"
  exit 1
fi

# --- Was jetzt noch zu tun ist ----------------------------------------
echo
gelb "========== JETZT NOCH VON HAND =========="
if [ "$MODUS" = "1" ]; then
  gelb "1. DNS: Eintrag 'tresor' auf $STANDBY aendern"
  gelb "2. Kollegen informieren: NOTBETRIEB – nur Passwoerter ansehen, NICHTS aendern!"
else
  gelb "1. Auf DEINEM PC in C:\\Windows\\System32\\drivers\\etc\\hosts eintragen:"
  gelb "      $STANDBY   $DOMAIN"
  gelb "2. ipconfig /flushdns  und Browser neu starten"
fi
gelb "3. https://$DOMAIN oeffnen, anmelden, Passwort ansehen"
gelb "Zurueck zum Normalbetrieb:  ./notfall-aus.sh"
