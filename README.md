# Talkie

Un talkie-walkie pour Apple Watch et iPhone, pour remplacer l'app qu'Apple a retirée dans watchOS 27.
Maintiens le bouton jaune et parle : ton proche t'entend en direct.

**Pour l'installer : [docs/PUBLIER.md](docs/PUBLIER.md).**

## Qui m'entend, et quand ?

| Chez ton proche | Ce qui se passe quand tu parles |
|---|---|
| App ouverte, montre ou iPhone | ta voix sort en direct, pendant que tu parles |
| App fermée ou iPhone verrouillé, mode *En direct* | ta voix sort toute seule **de l'iPhone**, avec un léger retard ; la montre vibre |
| Même situation, mode *Voix dans la notification* | ta voix sort comme son de la notification, à la fin du message, sans icône permanente ; pas en silencieux |
| Montre, *Rester à l'écoute* activé (10 min, 30 min, 1 h ou en continu), poignet baissé | ta voix sort en direct **de la montre** ; Apple limite chaque session à une heure, renouvelée en ouvrant l'app (à confirmer sur une vraie montre) |
| App fermée sur la montre, sans iPhone à portée | la montre vibre, on touche la notification pour écouter |

La dernière ligne est une limite d'Apple. Une app fermée ne peut pas lancer de son sur la montre, et le système
prévu pour ça, [PushToTalk](https://developer.apple.com/documentation/pushtotalk/ptchannelmanager), n'existe que sur
iPhone et iPad. L'ancienne app d'Apple n'était pas soumise à ces règles.

Toucher la notification sur la montre garde aussi la conversation ouverte, dix minutes par défaut.

**À la maison** (iPhone, *Quand Talkie est fermé*) : l'iPhone passe tout seul en *Voix dans la notification* à
l'arrivée et en *Notification simple* au départ. La montre propose alors de rester à l'écoute, en un geste. La
position reste sur les appareils.

*Rester à l'écoute* contourne cette limite avec une session prolongée (`physical-therapy`), prévue par Apple pour un
autre usage : l'App Store pourrait la refuser. Elle use davantage la batterie.

Piste non réalisée : sur la montre, CallKit permet de garder une vraie liaison ouverte écran éteint, à condition
que l'autre « décroche » une première fois. Cela consomme beaucoup plus de batterie.

Astuce : *Réglages › Général › Revenir à l'horloge › Talkie › Après 1 heure* garde l'app au premier plan plus
longtemps quand on relève le poignet.

## Comment ça marche

```
Shared/Core      logique, chiffrement, appels au serveur (sans interface)
Shared/Platform  micro, trousseau, notifications, lien iPhone ↔ montre
Shared/Views     le bouton
VoiceNotification  le module qui met la voix dans la notification de l'iPhone
iOS, Watch       les deux interfaces, et l'écoute automatique de l'iPhone
supabase         le serveur : une base et une fonction
```

- **Voix** : envoyée par petits morceaux pendant qu'on parle (ADPCM, 8 Ko/s, 60 s maximum), chiffrée de bout en bout (Curve25519 + ChaChaPoly). Effacée du
  serveur dès l'écoute ; jamais écoutée, elle devient inaccessible après 24 h et le nettoyage quotidien l'efface.
  Le serveur voit les
  prénoms, qui parle à qui et quand, mais pas le contenu.
- **Compte** : pas d'e-mail ni de mot de passe. L'identité est dans le trousseau et l'iPhone la donne à la montre.
- **Direct** : attentes longues en HTTPS. La montre interdit les connexions « temps réel » hors appel ou lecture
  audio ([TN3135](https://developer.apple.com/documentation/technotes/tn3135-low-level-networking-on-watchos)).

## Développer

Sur un Mac : `brew install xcodegen && xcodegen generate && open Talkie.xcodeproj`. Sans `TALKIE_API_HOST`,
l'app démarre en mode démo, où les amis répètent ce qu'on dit.

Serveur : `DATABASE_URL=postgres://… scripts/test-server.sh` (Deno, `psql` et une base vide).
