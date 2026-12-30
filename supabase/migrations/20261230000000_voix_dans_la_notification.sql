-- L'iPhone veut la voix comme son de notification : on l'alerte une fois le message complet.
alter table public.talkie_devices add column voice boolean not null default false;
