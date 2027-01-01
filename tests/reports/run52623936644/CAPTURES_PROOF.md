# CAPTURES_PROOF — run 52623936644 (v29, 29/12/2026) — **CHAÎNE VERTE + BOOT SAIN, chiffrement TOUJOURS absent**

> **Ce que ce run PROUVE** : la chaîne complète (build → sign → ISO →
> installation 2611 s → **boot sain sans emergency mode** → SSH réel 202 s
> → mesures complètes → captures) avec **`nofail` sur /boot et /boot/efi**
> (correction 01/01 : les UUIDs fantômes persistent — `5C8C-BF8C` — mais
> n'arrêtent plus le boot). La boucle de test est PROPRE et STABLE.

## Mesures réelles (SSH)

| Mesure | Valeur |
|---|---|
| SELinux | **enforcing** ✅ (critère doc 09) |
| RAM au repos | 1101 Mo ✅ (objectif ≤ 1,8 Go) |
| Noyau installé | 7.3.11-300.fc45 |
| Boot TCG | 4 min 48 (non représentatif) |
| Installation | 2611 s TCG |

## CORRECTION (01/01/2027 — analyse GLM 5.3, pré-run v30)

Les conclusions initiales ci-dessous sont **CORRIGÉES** après analyse du
fichier réellement servi + de l'historique git :

1. **Le piège du code mort (v20→v29) — RACINE de toute la saga** : le sed
   chiffrement écrivait `ks-hybrid-final.cfg`, un fichier **JAMAIS SERVI**.
   Le kickstart réellement servi (`ks-final.cfg`) était construit depuis
   le stub BRUT (`cat "$OSBUILD_KS"`) : `%include` + **`autopart --nohome
   --type=plain --fstype=xfs` NON chiffré**. Le log CI imprimait
   « autopart après sed »… sur le fichier mort.
   → **AUCUN run depuis v20 n'a servi `autopart --encrypted`** : les
   conclusions « Anaconda ignore --encrypted dans le flux ostree » (v27b)
   et « auto-déploy écrase le partitionnement » (v29) sont **RÉFUTÉES** ;
   « racine XFS directe + 0 crypt » (v26/v27b/v29) s'explique
   intégralement par l'autopart BRUT servi.
2. **`osbuild-base.ks` est un fichier simple à la RACINE de l'ISO** — le
   v29 le cherchait dans `$WORK` SANS JAMAIS l'extraire (« introuvable »
   fallacieux). Contenu officiel documenté (osbuild/bib-kickstart-demo +
   lab Red Hat rhde-bootc-provision) : `ostreecontainer
   --url=/run/install/repo/container --transport=oci` + `%post bootc
   switch --mutate-in-place …`. Le `%include` du stub servi a BIEN résolu
   au runtime → le claim « auto-déploy SANS directive » est **RÉFUTÉ**.
3. **findmnt SOURCE / = composefs : mesure TOUJOURS ambiguë** (tout
   système ostree/bootc) — reste vrai. La preuve du chiffrement =
   `lsblk` TYPE=crypt + `findmnt /sysroot` (mesure ajoutée en v30).
4. **UUID ESP fantôme TOUJOURS présent en v29** (`5C8C-BF8C` — différent
   à chaque install : `8400-EC79` v27b, `9dcaf0` v28 → généré pendant
   l'install, probable étape bootloader du chemin ostree) — **nofail fait
   son travail** : plus d'emergency mode, boot complet jusqu'à SSH.

## v30 (poussé + dispatché le 01/01/2027) — le fix central

- **Serve le stub SEDDÉ** : `autopart --nohome --type=plain --fstype=xfs
  --encrypted --luks-version=luks2 --passphrase=hybrios-test-2026`
  (options XFS du stub conservées — sans `--fstype`, le défaut autopart
  F45 serait btrfs).
- Le `%include` reste (directive de déploiement résolue au runtime,
  prouvé v29) ; `osbuild-base.ks` EXTRAIT + archivé comme preuve.
- **ASSERTION anti-piège** : échec CI immédiat si le fichier SERVI n'est
  pas chiffré + kickstart servi archivé dans l'artefact
  (`ks-final-servi.cfg`).
- **Attendu** (si le chemin ostree honore `--encrypted`) : `lsblk` ≥ 1
  crypt (racine + swap), `findmnt /sysroot` = `/dev/mapper/luks-…`,
  crypttab présent, boot déverrouillé par la clé `/etc/cryptkey`
  (dracut regen du %post).
- **Repli v31 documenté** (si v30 prouve qu'`--encrypted` servi est
  ignoré) : basculer la directive extraite sur la commande kickstart
  `bootc --source-imgref oci:/run/install/repo/container`
  (pykickstart ≥ F43, Anaconda 45.30 = OK) — chemin recommandé par
  bootc.dev/bootc-filesystem-encryption.7. JAMAIS de sed
  ostreecontainer→bootc : `--url` ≠ `--source-imgref`.

## Captures

- shot-1 : greeter SDDM fonctionnel (horloge + carte de connexion) — à
  valider visuellement (thème OPALE vs défaut).
- shots 2-11 : écran quasi uniforme (idle/DPMS).

## Ce qui reste OUVERT

1. TPM guest ACPI (`Firmware Bug -22`) au boot — repli passphrase + clé
   crypttab = chemin principal (ADR-010 D2/D3) ; à investiguer pour la
   Phase 5 (dual boot).
2. UUID ESP fantôme (toléré par nofail, régénéré à chaque install) — à
   élucider si la Phase 5 en a besoin (le bootloader intégré de la
   commande `bootc` est une piste).
