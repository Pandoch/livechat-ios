# Livechat iOS

Version mobile (iPhone / iPad) du **Livechat** : l'app se lie à ton Livechat comme sur PC,
lit le salon `#livechat-dump`, et affiche les médias qu'on t'envoie dans une **fenêtre flottante
par-dessus tes autres apps** (Picture-in-Picture), avec le même rendu que l'overlay Windows
(pseudo + anneau vert, légende « meme » contourée, barre de temps verte, mode plein écran / audio).

Réalisé avec **Grok et Claude**, pour **la couscouscorp**.

---

## Comment ça marche (résumé)

- **Récepteur, pas émetteur.** On continue d'envoyer les médias avec `/send` depuis Discord.
  L'app iOS, elle, les **reçoit** et les affiche, comme le fait l'overlay sur PC.
- **Liage identique au PC.** Dans Discord : `/link` → choisis tes serveurs → copie le lien.
  Colle-le dans l'app (ou ouvre-le, il déclenche `livechat://`). Le lien est **chiffré
  (AES-256-GCM)** exactement comme pour le Launcher Windows : l'app déchiffre le token du bot,
  ton User ID et tes serveurs, et range le token dans le **Keychain** (jamais en clair sur le disque).
- **Lecture du dump.** L'app interroge `#livechat-dump` par l'API REST Discord (pas besoin d'être
  « hôte »), filtre comme le PC : préfixe `[LIVECHAT]`, au moins une pièce jointe, message de
  moins de 5 min, cible `everyone` ou ton ID, jamais deux fois le même.
- **Affichage par-dessus tout.** iOS n'autorise pas de vraie fenêtre « toujours au-dessus ».
  La seule voie validée par Apple est la **PiP** : l'overlay est rendu image par image dans une
  couche vidéo pilotée par `AVPictureInPictureController`. Tu appuies sur **Activer la fenêtre
  flottante**, tu retournes à ton app, et les livechats apparaissent dans la petite fenêtre PiP.

### Limites honnêtes (contraintes iOS, pas des bugs)

- Il faut **laisser l'app Livechat ouverte en arrière-plan** et la PiP active : iOS ne permet pas
  de se réveiller tout seul sans notification.
- Installée gratuitement (SideStore/AltStore), l'app **expire au bout de 7 jours** et doit être
  renouvelée (automatique avec SideStore/AltStore), **3 apps sideloadées max** par iPhone.
- Je n'ai pas pu tester sur un vrai iPhone : la première version demandera sûrement un ou deux
  ajustements une fois sur l'appareil (surtout le rendu vidéo en PiP et la rotation des vidéos).

---

## Compiler l'`.ipa` (sans Mac)

La compilation se fait **sur GitHub**, qui prête des machines macOS gratuitement pour les dépôts
publics. Rien à installer sur ton PC Windows.

1. Mets ce dossier dans un dépôt GitHub **public**, par ex. `Pandoch/livechat-ios`, branche `main`.
2. Le workflow `.github/workflows/build.yml` se lance tout seul : il installe XcodeGen, génère le
   projet Xcode, compile **sans signature** et publie `LivechatiOS.ipa` dans la release **`latest`**.
3. Lien de téléchargement stable :
   `https://github.com/Pandoch/livechat-ios/releases/latest/download/LivechatiOS.ipa`

## Installer sur l'iPhone

1. Installe **SideStore** (ou AltStore) en suivant leur guide officiel (une fois depuis le PC).
2. Active le **Mode développeur** : Réglages → Confidentialité et sécurité → Mode développeur.
3. Ouvre `LivechatiOS.ipa` dans SideStore pour la signer avec **ton** identifiant Apple et l'installer.
4. Lance l'app, lie ton Livechat (`/link`), active la fenêtre flottante.

---

## Structure

```
project.yml                 Spéc du projet (XcodeGen → Livechat.xcodeproj)
.github/workflows/build.yml  CI macOS : compile et publie l'.ipa
Sources/
  App/        LivechatApp, AppModel, RootView (UI), DisplayLayerView
  Linking/    LinkPayload (AES-GCM), SecretStore (Keychain + validation token)
  Discord/    DiscordRest, LivechatMessage (protocole), MediaPoller (lecture dump + routage)
  Overlay/    OverlayTheme, MediaAsset (téléchargement/préparation), FrameComposer (rendu fidèle)
  Pip/        PixelBufferUtils, PipEngine (PiP + file d'attente + audio arrière-plan)
Resources/    Info.plist, Assets (icône = logo couscous/flamme)
```

Le format des messages `[LIVECHAT]` et le lien `/link` sont **compatibles** avec la version PC :
un même serveur peut avoir des utilisateurs PC et iOS en même temps.
