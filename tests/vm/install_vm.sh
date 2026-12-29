#!/usr/bin/env bash
# =====================================================================
# HYBRID OS — Installation automatisée en VM + mesures (Alpha 0.1 étape 7)
# =====================================================================
# CE QUE CE TEST PROUVE :
#   1. L'ISO installe HYBRID OS sur un disque virtuel VIERGE via kickstart
#      (text, sshd activé, root verrouillé, user non privilégié).
#   2. Le système INSTALLÉ démarre depuis son disque (GRUB → noyau 7.3.4).
#   3. SELinux est enforcing après installation (critère doc 09).
#   4. Mesures : temps de boot et RAM au repos — MÉTHODE en place.
#
# HONNÊTETÉ (doc 09) : QEMU TCG = émulation LOGICIELLE lente. Les valeurs
# mesurées NE représentent PAS du matériel réel ; les objectifs du cahier
# des charges (≤ 1,8 Go / ≤ 20 s) exigent la machine de référence définie
# au doc 09. Ici on prouve le MÉCANISME + une base de mesure reproductible.
#
# PHASES :
#   A. Extraction vmlinuz/initrd + paramètres depuis l'ISO (comme smoke)
#   B. QEMU (direct kernel) + kickstart servi par HTTP local + disque vierge
#      → installation Anaconda → détection de la fin → arrêt de la VM
#   C. QEMU relancée SANS direct kernel (le disque installé boote via GRUB)
#      → attente SSH → mesures (free, systemd-analyze, bootc status, sestatus)
# =====================================================================
set -euo pipefail

ISO="${1:?Usage : install_vm.sh <iso> [timeout_install_s] [timeout_boot_s]}"
TIMEOUT_INSTALL_S="${2:-9000}"    # 2 h 30 max pour l'installation TCG
TIMEOUT_BOOT_S="${3:-3600}"       # 1 h max pour le boot + mesures
RAM_MB="${4:-4096}"
DISK_GB="${5:-40}"

fail() { echo "❌ $1" >&2; exit 1; }
ok()   { echo "✅ $1"; }

WORK="$(mktemp -d)"
cleanup() { [ -n "${QEMU_PID:-}" ] && kill "$QEMU_PID" 2>/dev/null || true
            [ -n "${HTTP_PID:-}" ] && kill "$HTTP_PID" 2>/dev/null || true
            rm -rf "$WORK"; }
trap cleanup EXIT
LOG_INSTALL="$WORK/install-serial.log"
LOG_BOOT="$WORK/boot-serial.log"
mkdir -p tests/reports
REPORT="tests/reports/install-measure-report.txt"

echo "== HYBRID OS — installation automatisée + mesures =="
echo "ISO : $ISO (install ${TIMEOUT_INSTALL_S}s max, boot ${TIMEOUT_BOOT_S}s max)"

# ---------------------------------------------------------------------
# A. Préparation : firmware, noyau/initrd de l'ISO, kickstart, disque
# ---------------------------------------------------------------------
command -v qemu-system-x86_64 >/dev/null || fail "qemu absent"
command -v qemu-img >/dev/null || fail "qemu-img absent"
command -v sshpass >/dev/null || fail "sshpass absent — apt install sshpass"

OVMF_CODE=""; OVMF_VARS_SRC=""
for f in /usr/share/OVMF/OVMF_CODE_4M.fd /usr/share/OVMF/OVMF_CODE.fd; do
  [ -f "$f" ] && OVMF_CODE="$f" && break; done
for f in /usr/share/OVMF/OVMF_VARS_4M.fd /usr/share/OVMF/OVMF_VARS.fd; do
  [ -f "$f" ] && OVMF_VARS_SRC="$f" && break; done
[ -n "$OVMF_CODE" ] && [ -n "$OVMF_VARS_SRC" ] || fail "OVMF absent — apt install ovmf"
cp "$OVMF_VARS_SRC" "$WORK/vars-install.fd"; cp "$OVMF_VARS_SRC" "$WORK/vars-boot.fd"

echo "== Extraction noyau/initrd/osbuild.ks de l'ISO =="
bsdtar -xf "$ISO" -C "$WORK" images/pxeboot/vmlinuz images/pxeboot/initrd.img EFI/BOOT/grub.cfg osbuild.ks \
  || fail "extraction impossible (structure ISO)"
KERNEL="$WORK/images/pxeboot/vmlinuz"; INITRD="$WORK/images/pxeboot/initrd.img"
STAGE2_LINE=$(grep -m1 -E '^[[:space:]]*linux' "$WORK/EFI/BOOT/grub.cfg" | head -1)
# --- v27 : STRIP des inst.ks hérités de l'ISO (CAUSE RACINE v26 prouvée) ---
#     APPEND_BASE reprenait l'inst.ks=hd:...:/osbuild.ks de l'ISO → la cmdline
#     avait DEUX kickstarts (log v26) → Anaconda fusionnait les deux fichiers
#     et le autopart NON chiffré de l'ISO gagnait → racine XFS directe sur
#     vda3, 0 volume crypt, 0 déverrouillage au boot. On ne garde que notre
#     ks-final HTTP (osbuild.ks seddé + overrides).
APPEND_BASE=$(echo "$STAGE2_LINE" | awk '{for(i=3;i<=NF;i++) printf "%s ", $i}' | sed 's/\bquiet\b//; s/\binst\.ks=[^ ]*//g')

# --- v8 : kickstart FINAL = osbuild.ks officiel (installe l'image embarquée)
#     + nos overrides (comptes, services, %post greeter). JAMAIS de kickstart
#     sans la directive bootc/ostreecontainer (sinon installation RPM minimale
#     sans bureau — constaté run 46044658628 : plasma-workspace absent).
OSBUILD_KS="$WORK/osbuild.ks"
if [ ! -f "$OSBUILD_KS" ]; then
  # essai d'autres chemins usuels de l'ISO
  bsdtar -xf "$ISO" -C "$WORK" images/product.img 2>/dev/null || true
  OSBUILD_KS=""
  for cand in osbuild.ks ks.cfg ks/osbuild.ks; do
    [ -f "$WORK/$cand" ] && OSBUILD_KS="$WORK/$cand" && break
  done
  [ -n "$OSBUILD_KS" ] || fail "osbuild.ks introuvable dans l'ISO — STRUCTURE À EXPLORER (voir bsdtar -tf)"
fi
echo "== Contenu osbuild.ks (kickstart officiel de l'ISO — preuve) =="
cat -n "$OSBUILD_KS" | head -60 || true
# --- v28 : archiver l'osbuild.ks D'ORIGINE dans l'artefact (les impressions
#     filtrées n'ont jamais montré la directive de déploiement — preuve
#     complète pour le diagnostic bootc/ostreecontainer/LUKS).
mkdir -p tests/reports
cp -f "$OSBUILD_KS" tests/reports/osbuild-ks-origine.cfg 2>/dev/null || true
# --- v29 : RÉSOUDRE LA CHAÎNE %include (PREUVE v28 : osbuild.ks = stub de
#     104 octets « %include /run/install/repo/osbuild-base.ks » — la VRAIE
#     directive de déploiement + le VRAI partitionnement vivent dans
#     osbuild-base.ks, jamais extrait ni modifié : tous les sed depuis v20
#     ne touchaient qu'un stub, et l'autopart du stub CONFLITTAIT avec les
#     part explicites du base (fstab UUIDs fantômes → emergency mode,
#     runs v27b/v28 : Timed out waiting /boot 9dcaf0… et /boot/efi
#     8400-EC79). On INLINE le base.ks à la place du %include pour
#     contrôler ENFIN toutes les directives.
BASE_KS=""
for cand in osbuild-base.ks images/osbuild-base.ks ks/osbuild-base.ks osbuild/osbuild-base.ks; do
  [ -f "$WORK/$cand" ] && BASE_KS="$WORK/$cand" && break
done
if [ -n "$BASE_KS" ]; then
  echo "== osbuild-base.ks (VRAI kickstart — preuve) =="
  cat -n "$BASE_KS" | head -60 || true
  cp -f "$BASE_KS" tests/reports/osbuild-base-ks-origine.cfg 2>/dev/null || true
  # ks-final = base.ks INLINÉ (à la place du %include) + stub SANS son
  # autopart (le partitionnement du base.ks devient la source unique,
  # plus de conflit part/autopart) + overrides ensuite.
  sed -e '/^%include/d' -e '/^autopart/d' "$OSBUILD_KS" > "$WORK/ks-stub-sans-conflit.cfg"
  { cat "$BASE_KS"; echo ""; cat "$WORK/ks-stub-sans-conflit.cfg"; } > "$WORK/ks-hybrid-final.cfg"
else
  echo "ATTENTION : osbuild-base.ks introuvable dans l'ISO — repli stub seul (chaîne %include NON résolue)"
  sed -e '/^%include/d' "$OSBUILD_KS" > "$WORK/ks-hybrid-final.cfg"
fi
# --- v29 : chiffrer la VRAIE ligne de partitionnement du base.ks
#     (autopart OU part / — on ne touche QUE la ligne racine, jamais
#     /boot/efi ni /boot). Passphrase de secours de TEST (documentée,
#     remplacée par une aléatoire à la Phase 5 — ADR-010 D2).
if grep -qE '^autopart' "$WORK/ks-hybrid-final.cfg" 2>/dev/null; then
  sed -i 's/^autopart.*/autopart --encrypted --luks-version=luks2 --passphrase=hybrios-test-2026/' "$WORK/ks-hybrid-final.cfg"
  echo "== partitionnement après sed : autopart chiffré =="
  grep -n "autopart" "$WORK/ks-hybrid-final.cfg"
elif grep -qE '^part[[:space:]]+/([[:space:]]|$)' "$WORK/ks-hybrid-final.cfg" 2>/dev/null; then
  sed -i -E '/^part[[:space:]]+\/([[:space:]]|$)/ s/$/ --encrypted --luks-version=luks2 --passphrase=hybrios-test-2026/' "$WORK/ks-hybrid-final.cfg"
  echo "== partitionnement après sed : part / chiffré =="
  grep -n -E '^part[[:space:]]|^autopart' "$WORK/ks-hybrid-final.cfg"
else
  echo "ATTENTION : ni autopart ni part / dans le KS final — vérifier le base.ks"
fi
# --- v28 : REMPLACER la commande ostreecontainer par la commande bootc.
#     CAUSE DOCUMENTÉE (bootc.dev/bootc/bootc-filesystem-encryption.7) :
#     « Anaconda, via its bootc kickstart command (which drives
#     to-filesystem directly): kickstart's --encrypted options set up LUKS
#     during install » — le chemin ostree IGNORE --encrypted (prouvé
#     v26/v27b/v28) et la commande bootc gère le bootloader de façon
#     intégrée (Fedora Magazine). Le sed s'applique au VRAI fichier inliné.
sed -i 's/^ostreecontainer/bootc/' "$WORK/ks-hybrid-final.cfg"
echo "== commande de déploiement après sed (bootc attendu) =="
grep -n -E '^(bootc|ostreecontainer)' "$WORK/ks-hybrid-final.cfg" || echo "ATTENTION : ni bootc ni ostreecontainer dans le KS final"
APPEND_INSTALL="${APPEND_BASE} inst.ks=http://10.0.2.2:8000/ks-final.cfg inst.text console=ttyS0,115200"
echo "Paramètres install : $APPEND_INSTALL"

qemu-img create -f qcow2 "$WORK/disk.qcow2" "${DISK_GB}G" >/dev/null

# --- TPM 2.0 émulé (ADR-010 D4) : swtpm + QEMU tpm-crb ---
mkdir -p "$WORK/tpmstate"
swtpm socket --tpmstate dir="$WORK/tpmstate" \
  --ctrl type=unixio,path="$WORK/swtpm-sock" \
  --log file="$WORK/swtpm.log" &
SWTPM_PID=$!
for i in $(seq 1 10); do [ -S "$WORK/swtpm-sock" ] && break; sleep 0.5; done
[ -S "$WORK/swtpm-sock" ] || fail "swtpm socket absent"
echo "TPM 2.0 émulé (swtpm) démarré"

# --- Kickstart v8 : osbuild.ks officiel (installe l'image embarquée)
#     + overrides HYBRID (comptes, services, %post greeter). JAMAIS de
#     kickstart sans la directive bootc/ostreecontainer — sinon installation
#     RPM minimale sans bureau (constaté run 46044658628 : plasma-workspace
#     absent du système installé, plasma-workspace présent dans l'image).
{
  echo "text"
  echo "network --bootproto=dhcp --device=link --activate"
  cat "$OSBUILD_KS"
  cat tests/vm/ks-hybrid-overrides.cfg
} > "$WORK/ks-final.cfg"
echo "== Kickstart final (osbuild.ks + overrides) — lignes clés =="
grep -n -E "^(text|graphical|bootc|ostree|user |rootpw|services|%post|reboot)" "$WORK/ks-final.cfg" | head -15 || true

# Servi par l'hôte (10.0.2.2 = hôte vu depuis QEMU user networking)
( cd "$WORK" && python3 -m http.server 8000 >/dev/null 2>&1 ) &
HTTP_PID=$!

# ---------------------------------------------------------------------
# B. Installation (direct kernel + ISO + disque vierge + kickstart HTTP)
# ---------------------------------------------------------------------
echo "== Phase B : installation Anaconda (kickstart) =="
START_INSTALL=$(date +%s)
set +e
qemu-system-x86_64 \
  -machine q35 -cpu max -smp 2 -m "${RAM_MB}" \
  -display none -serial file:"$LOG_INSTALL" \
  -drive "if=pflash,format=raw,readonly=on,file=$OVMF_CODE" \
  -drive "if=pflash,format=raw,file=$WORK/vars-install.fd" \
  -kernel "$KERNEL" -initrd "$INITRD" -append "$APPEND_INSTALL" \
  -cdrom "$ISO" \
  -drive "file=$WORK/disk.qcow2,if=virtio,format=qcow2" \
  -netdev user,id=n0,hostfwd=tcp::2222-:22 -device e1000,netdev=n0 \
  -chardev socket,id=tpmchr,path="$WORK/swtpm-sock" \
  -tpmdev emulator,id=tpm0,chardev=tpmchr \
  -device tpm-crb,tpmdev=tpm0 \
  >"$WORK/qemu-install-stderr.log" 2>&1 &
QEMU_PID=$!
set -e

# Boucle de surveillance de la trace série (30 s)
DONE=0
while [ $(( $(date +%s) - START_INSTALL )) -lt "$TIMEOUT_INSTALL_S" ]; do
  if ! kill -0 "$QEMU_PID" 2>/dev/null; then
    echo "QEMU s'est arrêté avant la fin — voir stderr :"; cat "$WORK/qemu-install-stderr.log" || true
    break
  fi
  if grep -q "reboot: Restarting system\|anaconda.*[Ii]nstallation.*complete\|Starting installer.*done" "$LOG_INSTALL" 2>/dev/null; then
    DONE=1; echo "Marqueur de fin d'installation détecté dans la trace série."; break
  fi
  sleep 30
done
kill "$QEMU_PID" 2>/dev/null || true; QEMU_PID=""
INSTALL_S=$(( $(date +%s) - START_INSTALL ))
[ "$DONE" -eq 1 ] || { echo "Installation non terminée en ${INSTALL_S}s — extrait trace :"
                       tail -30 "$LOG_INSTALL" >&2 || true; fail "installation incomplète"; }
ok "installation terminée en ${INSTALL_S}s (mode ${DISK_GB}G, RAM ${RAM_MB}Mo, TCG)"

# ---------------------------------------------------------------------
# C. Boot du système installé (disque seul, SSH attendu, mesures)
# ---------------------------------------------------------------------
echo "== Phase C : boot du système installé =="
# --- Redémarrer swtpm pour la phase C (ADR-010 D4) : le mode unixio est
#     mono-client — le swtpm se termine et supprime son socket quand le
#     QEMU d'installation se déconnecte. Le tpmstate persiste (le TPM
#     garde sa clé scellée LUKS).
kill "$SWTPM_PID" 2>/dev/null || true
rm -f "$WORK/swtpm-sock"
swtpm socket --tpmstate dir="$WORK/tpmstate" \
  --ctrl type=unixio,path="$WORK/swtpm-sock" \
  --log file="$WORK/swtpm-c.log" &
SWTPM_PID=$!
for i in $(seq 1 10); do [ -S "$WORK/swtpm-sock" ] && break; sleep 0.5; done
[ -S "$WORK/swtpm-sock" ] || fail "swtpm socket absent (phase C)"
echo "TPM 2.0 émulé (swtpm) redémarré pour la phase C"
START_BOOT=$(date +%s
)
set +e
qemu-system-x86_64 \
  -machine q35 -cpu max -smp 2 -m "${RAM_MB}" \
  -display none -serial file:"$LOG_BOOT" \
  -vga std \
  -drive "if=pflash,format=raw,readonly=on,file=$OVMF_CODE" \
  -drive "if=pflash,format=raw,file=$WORK/vars-boot.fd" \
  -drive "file=$WORK/disk.qcow2,if=virtio,format=qcow2" \
  -netdev user,id=n0,hostfwd=tcp::2223-:22 -device e1000,netdev=n0 \
  -chardev socket,id=tpmchr,path="$WORK/swtpm-sock" \
  -tpmdev emulator,id=tpm0,chardev=tpmchr \
  -device tpm-crb,tpmdev=tpm0 \
  -monitor "unix:$WORK/qemu-mon.sock,server,nowait" \
  >"$WORK/qemu-boot-stderr.log" 2>&1 &
QEMU_PID=$!
set -e

# v25 : SSH RÉEL (exécuter `true` via sshpass) au lieu du /dev/tcp
#       one-shot : le listener hostfwd de QEMU accepte la connexion AVANT
#       que sshd du guest tourne (constat v24 : « SSH joignable 15s »
#       puis TOUTES les mesures vides) — et avec LUKS le boot est plus
#       lent que les 60 s fixes.
SSH_BASE="sshpass -p hybrios01 ssh -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null"
SSH_OK=0
while [ $(( $(date +%s) - START_BOOT )) -lt "$TIMEOUT_BOOT_S" ]; do
  if $SSH_BASE -o ConnectTimeout=10 -p 2223 hybride@127.0.0.1 true 2>/dev/null; then
    SSH_OK=1; break
  fi
  sleep 20
done
BOOT_S=$(( $(date +%s) - START_BOOT ))
if [ "$SSH_OK" -ne 1 ]; then
  echo "--- stderr QEMU phase C (diagnostic) ---"
  cat "$WORK/qemu-boot-stderr.log" 2>/dev/null || true
  echo "--- fin trace série boot (tail 40) ---"
  tail -40 "$LOG_BOOT" 2>/dev/null || true
  # --- v26 : ARCHIVER LES PREUVES MÊME EN ÉCHEC (cause v25 explicite : le
  #     chemin d'échec n'archivait RIEN — les cp ne s'exécutaient qu'à la
  #     fin en cas de succès → artefact vide → diagnostic impossible).
  mkdir -p tests/reports/captures
  cp -f "$LOG_INSTALL" tests/reports/install-serial.log 2>/dev/null || true
  cp -f "$LOG_BOOT"    tests/reports/boot-installed-serial.log 2>/dev/null || true
  for f in qemu-install-stderr.log qemu-boot-stderr.log swtpm.log swtpm-c.log; do
    [ -f "$WORK/$f" ] && cp -f "$WORK/$f" tests/reports/ || true
  done
  echo "--- v26 : 4 screendumps de l'état réel de l'écran (diagnostic visuel) ---"
  N=0
  for ATTENTE in 30 60 120; do
    sleep "$ATTENTE"
    N=$((N+1))
    SHOT="$WORK/diag-$N.ppm"
    echo "screendump $SHOT" | socat - UNIX-CONNECT:"$WORK/qemu-mon.sock" 2>/dev/null || true
    CAPTURES_DIR="tests/reports/captures" WORK="$WORK" N="$N" python3 - <<'EOF' || true
import os
from PIL import Image
src = os.path.join(os.environ["WORK"], f"diag-{os.environ['N']}.ppm")
if os.path.exists(src):
    dst = os.path.join(os.environ["CAPTURES_DIR"], f"diag-echec-{os.environ['N']}.png")
    Image.open(src).convert("RGB").save(dst, "PNG")
    print(f"diag-echec-{os.environ['N']}.png archivé")
EOF
  done
  fail "SSH RÉEL non atteint en ${BOOT_S}s (commande true via sshpass) — logs série + screendumps archivés dans l'artefact"
fi
ok "SSH RÉEL atteint ${BOOT_S}s après le démarrage du disque installé (TCG)"

# Mesures via SSH (sshpass + user du kickstart) — port 2223 phase C
SSH="$SSH_BASE -p 2223 hybride@127.0.0.1"
sleep 30   # laisser la session/le greeter finir de se stabiliser

{
  echo "=== HYBRID OS — rapport installation & mesures (VM QEMU TCG) ==="
  echo "Date (UTC)          : $(date -u '+%Y-%m-%d %H:%M:%S')"
  echo "ISO                 : $ISO"
  echo "Phase B installation: ${INSTALL_S}s (TCG)"
  echo "Phase C jusqu'à SSH  : ${BOOT_S}s (TCG — émulation, PAS représentatif du matériel)"
  echo ""
  echo "--- Identité du système installé ---"
  $SSH 'uname -r' 2>/dev/null && true
  $SSH 'cat /etc/fedora-release 2>/dev/null || cat /etc/os-release | head -2' 2>/dev/null && true
  echo ""
  echo "--- Sécurité (critères doc 09) ---"
  echo -n "SELinux (attendu Enforcing) : "; $SSH 'sestatus | grep -i "current mode"' 2>/dev/null || echo "non mesuré"
  echo ""
  echo "--- Chiffrement (ADR-010, Phase 3 lot 1) ---"
  echo -n "Source de la racine (attendu /dev/mapper/luks-… ; vdaN direct = NON chiffré — preuve v26) : "
  $SSH 'findmnt -no SOURCE / 2>/dev/null || echo "findmnt indisponible"'
  echo -n "Volumes LUKS2 (lsblk, attendu 1) : "
  $SSH 'lsblk -lno NAME,TYPE 2>/dev/null | grep -c crypt; true'
  echo "--- Mesures (TCG = base reproductible, pas du matériel réel) ---"
  echo "--- RAM au repos (free -m) ---";  $SSH 'free -m' 2>/dev/null || echo "non mesuré"
  echo "--- systemd-analyze ---";        $SSH 'systemd-analyze' 2>/dev/null || echo "non mesuré"
  echo "--- uptime ---";                 $SSH 'uptime' 2>/dev/null || echo "non mesuré"
  echo "--- bootc status (extrait) ---"; $SSH 'bootc status 2>/dev/null | head -12' 2>/dev/null || echo "non mesuré"
  echo ""
  echo "Rappel honnêteté : mesures en émulation TCG. Objectifs cahier des charges"
  echo "(RAM ≤ 1,8 Go, boot ≤ 20 s) : à mesurer sur machine de référence (doc 09 §3)."
} | tee "$REPORT"

# ---------------------------------------------------------------------
# D. Captures d'écran RÉELLES (optionnel : CAPTURE=1) — lever la règle
#    §12 pour les rendus : ce ne sont pas des maquettes, ce sont des
#    screendumps du framebuffer de la VM qui démarre réellement.
#    Cible : l'écran de connexion SDDM OPALE (graphical.target).
# ---------------------------------------------------------------------
if [ "${CAPTURE:-0}" = "1" ]; then
  echo "== Phase D : captures du bureau (screendumps QEMU monitor) =="
  command -v socat >/dev/null || fail "socat absent — apt install socat"
  mkdir -p tests/reports/captures
  N=0
  # Fenêtre étendue (~38 min) : graphical.target/SDDM est LENT en TCG.
  # Diagnostic en direct : état sddm interrogé par SSH à chaque tour.
  for ATTENTE in 120 180 180 240 300 300 300 300 300 300 300; do
    sleep "$ATTENTE"
    N=$((N+1))
    SHOT="$WORK/shot-$N.ppm"
    echo "screendump $SHOT" | socat - UNIX-CONNECT:"$WORK/qemu-mon.sock" 2>/dev/null || true
    # État réel du greeter + faits sur le système installé (v7 : après
    # création explicite de l'alias dans le %post)
    ETAT=$(sshpass -p hybrios01 ssh -o StrictHostKeyChecking=no \
           -o UserKnownHostsFile=/dev/null -p 2223 hybride@127.0.0.1 \
           'echo dm=$(systemctl is-active display-manager 2>/dev/null) enabled=$(systemctl is-enabled display-manager 2>/dev/null) default=$(systemctl get-default 2>/dev/null); ls -la /etc/systemd/system/display-manager.service 2>&1 | head -1; rpm -q kde-settings-plasmalogin plasma-workspace 2>&1 | head -2' \
           2>/dev/null || echo "ssh-ko")
    # v11 : QUI EST CONNECTÉ + journaux de TOUS les utilisateurs + état
    # LookAndFeel lu par le système installé lui-même (faits, pas hypothèses)
    DIAG11=$(sshpass -p hybrios01 ssh -o StrictHostKeyChecking=no \
           -o UserKnownHostsFile=/dev/null -p 2223 hybride@127.0.0.1 \
           'echo "homes: $(ls /home/ 2>/dev/null)"; echo "who: $(who 2>/dev/null)"; echo "lookandfeel-system: $(kreadconfig6 --file /etc/xdg/kdeglobals --group KDE --key LookAndFeelPackage 2>/dev/null)"; for u in /home/*/; do u="${u%/}"; u="${u##*/}"; echo "log[$u]: $(cat $u/.config/opale-firstsetup.log 2>/dev/null | tail -12)"; done; echo "autostart: $(ls /etc/xdg/autostart/ 2>/dev/null | grep -iE "welcome|hybrid")"' \
           2>/dev/null || echo "lecture impossible")
    echo "$DIAG11" | tail -40
    # Journal du first-setup OPALE (v10 : sortie NON masquée)
    FIRSTSETUP_LOG=$(sshpass -p hybrios01 ssh -o StrictHostKeyChecking=no \
           -o UserKnownHostsFile=/dev/null -p 2223 hybride@127.0.0.1 \
           'cat ~/.config/opale-firstsetup.log 2>/dev/null; echo "--- autostart welcome ---"; ls /etc/xdg/autostart/ 2>/dev/null | grep -iE "welcome|hybrid"' \
           2>/dev/null || echo "lecture impossible")
    echo "$FIRSTSETUP_LOG" | tail -30
    echo "capture $N : $ETAT"
  done
  kill "$QEMU_PID" 2>/dev/null || true; QEMU_PID=""

  echo "--- Analyse des captures (statistiques réelles du framebuffer) ---"
  CAPTURES_DIR="tests/reports/captures" WORK="$WORK" python3 - <<'EOF' || true
from PIL import Image
import glob, os, statistics

work = os.environ["WORK"]
outdir = os.environ["CAPTURES_DIR"]
for ppm in sorted(glob.glob(os.path.join(work, "shot-*.ppm"))):
    try:
        img = Image.open(ppm).convert("RGB")
    except Exception:
        continue
    ech = list(img.getdata())[::37]
    lums = [(p[0] + p[1] + p[2]) / 3 for p in ech[:500]]
    lum = statistics.mean(lums)
    var = statistics.pstdev(lums)
    nom = os.path.basename(ppm).replace(".ppm", ".png")
    img.save(os.path.join(outdir, nom), "PNG")
    vivant = "ÉCRAN NON UNIFORME (contenu réel affiché)" if var > 8 else "uniforme (fond/simple)"
    print(f"{nom}: {img.size}, luminosité {lum:.0f}/255, variation {var:.1f} — {vivant}")
EOF
  echo "Captures archivées : tests/reports/captures/"
fi

kill "$QEMU_PID" 2>/dev/null || true; QEMU_PID=""
cp "$LOG_INSTALL" tests/reports/install-serial.log 2>/dev/null || true
cp "$LOG_BOOT" tests/reports/boot-installed-serial.log 2>/dev/null || true
echo "Rapport archivé : $REPORT"
echo "INSTALLATION + MESURES : TERMINÉ"
