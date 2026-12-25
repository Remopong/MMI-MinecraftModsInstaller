<!-- T0070 : brouillon qwen3:14b, corrigé après relecture de setup.ps1 -->
# MMI - Fiche de dépannage pour les joueurs

Les erreurs s'affichent en rouge après `[ERREUR]`, les avertissements en jaune.

| Message affiché | Ce que ça veut dire | Quoi faire |
|---|---|---|
| Launcher Minecraft introuvable (...). Installe le launcher officiel et lance-le une fois. | Le script ne trouve pas ton launcher. | Installe le launcher officiel, lance-le une fois, ferme-le, puis relance setup.bat. |
| Ferme le launcher Minecraft avant de lancer setup.bat, puis relance-le. | Le launcher ou le jeu est encore ouvert. | Ferme-le, puis relance setup.bat. |
| GitHub inaccessible, utilisation des fichiers locaux. (...) | Avertissement : la dernière version du pack n'a pas pu être téléchargée, l'installation continue avec tes fichiers. | Vérifie ta connexion et relance setup.bat pour avoir la dernière version. |
| Echec du telechargement : (adresse) | Un fichier (Java, NeoForge ou un mod) n'a pas pu être téléchargé. | Vérifie ta connexion, puis relance setup.bat. |
| L'installation de NeoForge a echoue (code ...). | NeoForge ne s'est pas installé. | Relance setup.bat. Si ça recommence, envoie une capture de la fenêtre à l'hôte. |
| Fichier corrompu : (nom du mod). Relance setup.bat. | Un mod a été mal téléchargé. | Relance setup.bat. Si ça recommence, envoie une capture à l'hôte. |
| Copie de kubejs echouee (code ...). | Les scripts du serveur n'ont pas pu être copiés. | Ferme le jeu et relance setup.bat. Si ça recommence, envoie une capture à l'hôte. |
| Import des serveurs enregistres ignore (...) | Avertissement : tes serveurs enregistrés n'ont pas été recopiés, le reste s'installe. | Ajoute le serveur à la main dans le jeu si besoin. |
| Un autre message après [ERREUR] | Une erreur imprévue. | Envoie une capture de la fenêtre à l'hôte. |

## Ce que le script supprime, écrase ou garde

- Il supprime seulement les mods qu'il avait installés et qui ne sont plus dans le pack ; ceux que tu as ajoutés restent.
- Il écrase à chaque fois les configs du pack, sauf les configs « client » et Distant Horizons déjà présentes.
- Le dossier `kubejs` du profil MMI est recopié à l'identique : tout fichier que tu y ajoutes est supprimé.
- Ton `.minecraft` normal garde ses options et ses serveurs : ils sont seulement copiés vers le profil MMI.
- Les fichiers de profils du launcher sont sauvegardés (`.mmi-backup`) avant d'être modifiés.
