# Publier Talkie sur TestFlight

Tout se fait depuis un navigateur, sans Mac. C'est la même méthode que pour StyleMatch.

## 1. Le serveur (Supabase)

Crée un **nouveau** projet gratuit sur [supabase.com](https://supabase.com/dashboard), région Europe. Note :

- le mot de passe de la base, choisi à la création ;
- la référence du projet (*Project Settings › General › Reference ID*).

L'offre gratuite est limitée à deux projets actifs.

## 2. La clé de notifications Apple (APNs)

[developer.apple.com › Keys](https://developer.apple.com/account/resources/authkeys/list) › **+** ›
coche **Apple Push Notifications service (APNs)**. Si Apple demande un environnement, choisis
**Sandbox & Production**, et une clé valable pour toute l'équipe (*Team Scoped*).
Télécharge le fichier `.p8` : il n'est proposé qu'une fois.

Cette clé est différente de la clé App Store Connect. Si tu as gardé celle créée pour Tribu, elle convient.

## 3. Les secrets GitHub

Dépôt › *Settings › Secrets and variables › Actions › New repository secret*.

| Secret | Valeur |
|---|---|
| `APPLE_TEAM_ID` | le même que pour StyleMatch |
| `ASC_KEY_ID` | le même |
| `ASC_ISSUER_ID` | le même |
| `ASC_KEY_P8` | le même : contenu entier du fichier `.p8` App Store Connect (clé de rôle Admin) |
| `SUPABASE_ACCESS_TOKEN` | le même |
| `SUPABASE_PROJECT_REF` | la référence du **nouveau** projet (étape 1) |
| `SUPABASE_DB_PASSWORD` | le mot de passe du **nouveau** projet (étape 1) |
| `APNS_KEY_ID` | identifiant de la clé de l'étape 2 (10 caractères) |
| `APNS_KEY_P8` | contenu entier du fichier `.p8` de l'étape 2 |

Un secret GitHub ne peut pas être relu : il faut repartir des valeurs d'origine.

## 4. Lancer

1. *Actions › **Serveur** › Run workflow*. Il doit finir en vert.
2. *Actions › **TestFlight** › Run workflow*. **La première fois, il s'arrête exprès**, après avoir créé
   les identifiants `com.julienpansaerts.talkie`, `com.julienpansaerts.talkie.watchkitapp` et
   `com.julienpansaerts.talkie.voix`.
3. [Identifiers](https://developer.apple.com/account/resources/identifiers/list) › `com.julienpansaerts.talkie` :
   vérifie que **Push to Talk** est coché, sinon coche-le et enregistre.
   Il faut aussi un **App Group**, qui permet à la notification de jouer la voix :
   - [App Groups](https://developer.apple.com/account/resources/identifiers/list/applicationGroup) › **+** ›
     *App Groups*, description `Talkie`, identifiant `group.com.julienpansaerts.talkie` ;
   - retour aux *App IDs* : dans `com.julienpansaerts.talkie`, à côté de **App Groups**, touche *Configure*,
     coche ce groupe et enregistre ; fais de même dans `com.julienpansaerts.talkie.voix`.
4. [App Store Connect](https://appstoreconnect.apple.com/apps) › **+** › *Nouvelle app* : plateforme iOS,
   langue français, identifiant `com.julienpansaerts.talkie`, SKU `talkie`. Le nom doit être unique sur
   l'App Store : « Talkie » seul est sûrement pris, essaie par exemple « Talkie Famille ».
   L'icône affichera toujours « Talkie ».
5. Relance **TestFlight**. Le build apparaît 10 à 30 minutes après.

## 5. Inviter tes proches

App Store Connect › ton app › **TestFlight** :

- **Toi** : crée un groupe de *tests internes* et ajoute-toi. C'est disponible tout de suite.
- **Tes proches** : crée un groupe de *tests externes*, ajoute le build, puis active le **lien public**.
  Apple vérifie le premier build, souvent en un jour environ.

Chacun installe l'app TestFlight sur son iPhone et ouvre le lien. Pour la montre, il faut ensuite toucher
*Installer* sur la fiche de Talkie dans TestFlight ou dans l'app Watch.

Un build expire après 90 jours. Le workflow en renvoie un tous les deux mois ; il te reste à l'ajouter au
groupe externe.

## Premier réglage, sur chaque iPhone

À la première ouverture, choisis ce que fait l'iPhone quand Talkie est fermé. On peut changer ensuite avec
**Quand Talkie est fermé**.

- **En direct** : la voix sort toute seule, même iPhone verrouillé. Apple impose alors un indicateur Talkie
  permanent en haut de l'écran, et une seule app de ce type peut être active à la fois.
- **Voix dans la notification** : la voix sort à la fin du message (29 s au maximum), sans indicateur. Rien ne sort
  en silencieux ou en mode Concentration. iPhone verrouillé et montre au poignet, la notification va à la montre.
- **Notification simple** : on la touche pour écouter.

Ne ferme pas Talkie en la balayant vers le haut dans le sélecteur d'apps : iOS peut alors cesser de la réveiller.

## En cas de problème

| Symptôme | Piste |
|---|---|
| Tout marche app ouverte, mais aucune notification | Supabase › *Edge Functions › talkie › Logs*, cherche `APNs`. `InvalidProviderToken` : mauvais `APNS_KEY_ID`, `APNS_KEY_P8` ou `APPLE_TEAM_ID`. |
| `No signing certificate` / `Cloud signing permission` | La clé App Store Connect n'a pas le rôle **Admin**. |
| La voix ne sort pas de l'iPhone verrouillé | Talkie › *Réglages › Diagnostic de l'écoute*. En direct : sans « message annoncé », la notification n'arrive pas ; « haut-parleur refusé » : iOS n'a pas ouvert le son. |
| « Mode démo » à l'ouverture | L'app a été compilée sans `SUPABASE_PROJECT_REF`. |
| La montre reste sur « Ouvre Talkie sur ton iPhone » | Ouvre l'app iPhone, montre à proximité, et attends quelques secondes. |
