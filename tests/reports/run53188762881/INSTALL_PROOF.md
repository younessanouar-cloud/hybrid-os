# INSTALL_PROOF — run 53188762881 (v30, 01/01/2027) — **PREMIER CHIFFREMENT LUKS2 APPLIQUÉ (à l'installation)**

> **Ce que ce run PROUVE** : le correctif v30 (fin du code mort v20→v29)
> a réellement servi `autopart --nohome --type=plain --fstype=xfs
> --encrypted --luks-version=luks2 --passphrase=…` et **Anaconda a
> appliqué le chiffrement pour la PREMIÈRE FOIS** — le chemin
> `ostreecontainer` HONORE `--encrypted` (la conclusion v27b « Anaconda
> ignore --encrypted dans le flux ostree » est définitivement réfutée :
> c'était un artefact du code mort).

## Preuve (trace série d'installation, `install-serial.log`)

    Creating disklabel on /dev/vda
    Creating luks on /dev/vda3
    Creating xfs on /dev/mapper/luks-503eae8b-5b50-47be-bc57-b532f3a14868
    Creating xfs on /dev/vda2
    Creating efi on /dev/vda1

- Installation **terminée en 2281 s** (kickstart chiffré servi — la
  preuve `ks-final-servi.cfg` est imprimée dans le log CI : autopart
  `--encrypted` + `%include` + overrides).
- Layout créé : vda1 ESP (efi) + vda2 `/boot` (xfs, non chiffré —
  normal, GRUB ne lit pas LUKS) + vda3 **LUKS2 → XFS** (racine).

## osbuild-base.ks — contenu RÉEL enfin extrait (preuve inédite, `osbuild-base-ks-origine.cfg`)

    ostreecontainer --url=/run/install/repo/container --transport=oci
    rootpw --lock
    lang en_US.UTF-8
    keyboard us
    timezone UTC
    clearpart --all
    network --device=link --bootproto=dhcp --onboot=on --activate
    %post --erroronfail
    set -e
    bootc switch --mutate-in-place --transport registry ghcr.io/younessanouar-cloud/hybridos:desktop-0.1.0-alpha.1
    # used during automatic image testing as finished marker
    if [ -c /dev/ttyS0 ]; then
      # continue on errors here, because we used to omit --erroronfail
      echo "Install finished" > /dev/ttyS0 || true
    fi
    %end

→ Confirme : la directive de déploiement est `ostreecontainer`
(résolue au runtime par le `%include` du stub servi), le `%post bootc
switch` re-pointe le système installé vers GHCR. Le warning v29 « A
network device with the name link has already been defined » = notre
`network` dupliqué avec celui du base.ks (bénin). Le marqueur
`Install finished` (fin d'installation automatique) est bien présent
dans la trace série.

## Ce qui a ÉCHOUÉ (cause explicite, HORS chiffrement)

**Phase C morte-née** :

    qemu-system-x86_64: -drive file=…disk.qcow2,if=virtio,format=qcow2:
    Failed to get "write" lock
    Is another process using the image?

Le QEMU d'installation n'avait pas encore relâché `disk.qcow2` au
moment du lancement du QEMU de boot (race SIGTERM → lancement
immédiat). SSH attendu 2401 s en pure perte : **aucune mesure de boot**
(pas de lsblk/findmnt/SELinux/captures). Ce n'est PAS un échec du
chiffrement — l'installation elle-même est verte et chiffrée.

**Fix v31** : (1) attendre la mort RÉELLE du QEMU B (60 s max →
SIGKILL → `wait`) avant la phase C ; (2) échec RAPIDE si le QEMU C
meurt dans les 5 premières secondes (stderr affiché immédiatement,
plus jamais 40 min d'attente inutile).

## Attendu au run v31 (boot du disque chiffré)

- Déverrouillage automatique par `/etc/cryptkey` (crypttab écrit + clé
  dracut régénérée par le `%post` des overrides) — si un prompt LUKS
  apparaît sur la console série au lieu du déverrouillage auto, la clé
  n'est pas entrée dans l'initramfs (dracut regen) → diagnostic
  immédiat dans le log.
- Puis mesures : `lsblk` ≥ 1 crypt, `findmnt /sysroot` =
  `/dev/mapper/luks-…`, SELinux enforcing, captures greeter →
  **jalon : premier système HYBRID OS chiffré BOOTÉ de bout en bout**.
