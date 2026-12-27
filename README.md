# Fold

Un explorateur de fichiers pour macOS, natif, rapide et épuré. Il fait ce que fait le Finder, et ce qui lui manque.

Swift 6, AppKit pour les fichiers, SwiftUI pour les surfaces flottantes. Aucune dépendance. macOS 26 ou plus récent.

## Ce que Fold apporte

- **Taper filtre.** Tapez n'importe où dans un dossier : la liste se resserre aussitôt. La pastille du bas étend la recherche aux sous-dossiers, puis au contenu des fichiers.
- **Une palette pour tout, ⌘K.** Dossiers récents, applications, commandes et fichiers du Mac, au même endroit. Avec ⌘L, elle devient un champ de chemin qui se complète tout seul.
- **La taille des dossiers**, calculée en arrière-plan et triable.
- **La carte du disque, ⇧⌘U.** Chaque élément occupe une surface proportionnelle à sa taille. Un clic entre dans un dossier, Supprimer remonte, Retour ouvre l'élément dans Fold. Les éléments trop petits pour que la carte affiche leur nom sont listés sous elle : tous les éléments du dossier apparaissent.
- **L'analyse complète.** « Analyser le disque » parcourt tout le disque de démarrage et dessine les dossiers les uns dans les autres, jusqu'aux fichiers. Les petits fichiers d'un dossier sont réunis en un seul bloc, pour que les totaux restent exacts. Les dossiers protégés par macOS ne sont pas lus tant que Fold n'a pas l'accès complet au disque, et le bouton « Accorder l’accès au disque… » y mène.
- **L'encoche, en option.** Passez le pointeur sur l'encoche pour voir l'étagère, les dossiers récents, l'espace disque et la météo ; on peut aussi y glisser des fichiers. Réglages › Encoche. La météo utilise votre position approximative, arrondie à une dizaine de kilomètres, et l'envoie à [Open-Meteo](https://open-meteo.com) ; elle se coupe dans les réglages.
- **Couper et coller de vrais fichiers**, avec ⌘X et ⌘V.
- **Double panneau, ⌘P.** ⇧⌘C copie et ⇧⌘V déplace vers l'autre côté.
- **Une étagère, ⌘S,** où poser des fichiers pris à plusieurs endroits avant de les ranger d'un coup.
- **Renommage en lot** avec aperçu : recherche, expressions régulières, numérotation, dates.
- **Tout s'annule**, y compris un remplacement, une fusion ou un renommage en lot. Seule exception : la suppression définitive, qui demande confirmation.
- **Rien n'est écrasé en silence.** En cas de conflit, Fold demande ; ce qui est remplacé part à la corbeille, si le disque en a une. Une copie n'apparaît qu'une fois complète, et un déplacement entre deux disques n'efface l'original qu'après vérification.
- **L'état Git** des dossiers suivis, dans la liste et l'en-tête.
- **Un inspecteur, ⌘I,** avec aperçu, dimensions, durée, provenance et empreinte SHA-256.
- **Aucun `.DS_Store`** dans vos dossiers : Fold garde ses réglages chez lui.

Et le reste : liste, grille et colonnes, onglets, Coup d'œil, étiquettes, création de zip et extraction de la plupart des archives, terminal, partage, iCloud Drive et autres espaces en ligne.

## Clavier

| Touche | Action |
| --- | --- |
| lettres | filtrer le dossier |
| Espace | Coup d'œil |
| Retour | renommer, ou ouvrir (au choix dans les réglages) |
| ⌘↓ ⌘↑ | ouvrir, dossier parent |
| ← → | replier et déplier un dossier dans la liste |
| ⌘K, ⌘L | palette, aller à un chemin |
| ⌘1 ⌘2 ⌘3 | grille, liste, colonnes |
| ⌘T, ⌘P | nouvel onglet, double panneau |
| ⌥⌘V | déplacer ici ce qui a été copié |
| ⇧⌘R | renommer, en lot s'il y a plusieurs éléments |
| ⌃⌘T | ouvrir le dossier dans le terminal |
| ⇧⌘. | éléments masqués |
| ⇧⌘U | carte du disque |

Toutes les commandes sont dans la barre de menus, donc aussi dans la palette.

## Compiler

Ouvrez `Fold.xcodeproj` dans Xcode, puis ⌘R. En ligne de commande :

```sh
xcodebuild -project Fold.xcodeproj -scheme Fold -configuration Release -derivedDataPath build
open build/Build/Products/Release/Fold.app
```

macOS demande une autorisation à la première visite de Bureau, Documents ou Téléchargements. Pour les donner toutes d'un coup, et voir la corbeille : Réglages Système › Confidentialité et sécurité › Accès complet au disque.

### Signature

Sans identifiant d'équipe, la compilation s'arrête avec « Signing for "Fold" requires a development team », dans Xcode comme en ligne de commande. Deux solutions :

- avec votre compte Apple Developer : `cp Config/Signing.example.xcconfig Config/Signing.xcconfig`, puis renseignez `DEVELOPMENT_TEAM` dans ce fichier. Il est ignoré par git ;
- sans compte : ajoutez `CODE_SIGNING_ALLOWED=NO` à la commande `xcodebuild`.

## Organisation

- `FoldCore/` : tout ce qui n'a pas d'interface. Lecture des dossiers, tri, recherche, opérations sur les fichiers, archives, Git. C'est la partie testée.
- `Fold/` : l'application. `Pane` pour un panneau de fichiers, `Window` pour les onglets et la fenêtre, `Overlay` pour la palette et l'étagère, `Operations`, `Inspector`, `Sidebar`, `Settings`.
- `Fold/App/DebugHarness.swift` : pilote l'application par un petit script pour les essais. Compilé seulement en Debug (`#if DEBUG`), il n'est pas dans l'application Release.

```sh
swift test --package-path FoldCore
```

Les essais travaillent dans des dossiers jetables, avec leur propre corbeille. `FOLD_TEST_VOLUME=/Volumes/X` ajoute ceux qui copient d'un disque à l'autre.

## Licence

Fold est distribué sous licence MIT. Voir le fichier `LICENSE`.
