# ADR-010 — Chiffrement LUKS2 + TPM 2.0 (Phase 3, doc 06)

> **Décision** : chiffrement au repos **LUKS2 par défaut** sur la partition
> racine, avec **liaison TPM 2.0 (Clevis)** quand un TPM est présent et
> **passphrase de secours toujours possible** (jamais TPM seul).
> Conforme au doc 06 : « TPM 2.0 lorsque disponible, sans rendre la
> récupération impossible ».

## Décisions

| ID | Décision | Motif |
|---|---|---|
| D1 | LUKS2 sur `/` (la partition racine), ext4 dedans | Standard Fedora, `--luks-version=luks2` kickstart natif |
| D2 | **Passphrase de secours obligatoire** (jamais TPM seul) | Le TPM peut casser (firmware, batterie CMOS, mainboard) — la récupération ne dépend jamais du seul TPM |
| D3 | **Clevis TPM2 auto-bind en %post** quand `/dev/tpmrm0` existe | Déverrouillage automatique au boot sans saisie |
| D4 | VM de test : **TPM 2.0 émulé (swtpm + tpm-crb)** dans QEMU | Prouver le mécanisme en CI sans matériel |
| D5 | `/boot` non chiffré (bootc gère le bootc via GRUB) | Le chiffrement de /boot sépare le déverrouillage — hors v1 (risque, complexité), documenté en limite |
| D6 | Swap : partition LUKS2 chiffrée ou zram | L'hibernation n'est pas un objectif v1 (non promis) |

## Le kickstart (modifications)

```kickstart
# Partitionnement (disque virtuel vierge uniquement — VM test)
clearpart --all --initlabel --disklabel=gpt
reqpart --add-boot
part / --grow --fstype xfs --encrypted --luks-version=luks2 \
       --passphrase=hybrios-test-2026   # passphrase de secours de TEST,
                                        # remplacée par une générée aléatoire
                                        # à l'installation réelle (Phase 5)

%post
# Clevis : déverrouillage automatique par TPM 2.0 si un TPM est présent
if dnf -y install clevis clevis-luks clevis-tpm2 && [ -c /dev/tpmrm0 ]; then
  clevis luks bind -d $(lsblk -lno NAME,TYPE | awk '$2=="crypt"{print $1; exit}') \
    tpm2 '{}' 2>&1 | sed 's/^/OPALE-TPM: /'
else
  echo "OPALE-TPM: pas de TPM détecté — passphrase de secours seule" >&2
fi
systemctl set-default graphical.target
%end
```

## Ce que le test CI prouvera

1. L'installation démarre avec LUKS2 (partition crypt dans `lsblk`)
2. **Au premier boot : déverrouillage automatique par TPM 2.0** (aucune
   saisie — la session autologin atteinte = preuve)
3. `clevis luks list` montre le bind tpm2
4. La passphrase de secours déverrouille aussi (testée manuellement ensuite)

## Ce que le test ne prouve pas (honnêteté)

- Pas de protection contre l'extraction des clés TPM par des attaques
  physiques avancées (limite documentée doc 06)
- `/boot` et l'ESP non chiffrés (limite D5)
- La passphrase de secours de TEST est documentée (VM) — remplacée par
  une passphrase aléatoire à la Phase 5 (machine réelle)

## Matériel

| Config | TPM |
|---|---|
| VM CI (QEMU) | swtpm émulé (tpm-crb) |
| Machine physique (Phase 5) | TPM 2.0 réel (Intel PTT / AMD fTPM) — détection à l'installation |
