-- Talkie : tout passe par l'Edge Function « talkie ».
-- RLS est activé sans aucune règle : l'API publique de Supabase ne peut rien lire.

create table public.talkie_users (
  id uuid primary key default gen_random_uuid(),
  name text not null check (char_length(name) between 1 and 30),
  emoji text not null check (char_length(emoji) between 1 and 16),
  code text not null unique,
  public_key text not null,
  token_hash text not null unique,
  available boolean not null default true,
  -- L'app est ouverte quelque part et attend des messages, au moins jusqu'à cette heure.
  listening_until timestamptz not null default '-infinity',
  created_at timestamptz not null default now()
);

create table public.talkie_devices (
  token text primary key,
  user_id uuid not null references public.talkie_users on delete cascade,
  topic text not null,
  sandbox boolean not null default false,
  updated_at timestamptz not null default now()
);
create index on public.talkie_devices (user_id);

-- Une ligne = « from_id veut parler à to_id ». Amis = une ligne dans chaque sens.
create table public.talkie_links (
  from_id uuid not null references public.talkie_users on delete cascade,
  to_id uuid not null references public.talkie_users on delete cascade,
  created_at timestamptz not null default now(),
  primary key (from_id, to_id),
  check (from_id <> to_id)
);
create index on public.talkie_links (to_id);

-- Un message arrive par morceaux, pendant que la personne parle.
-- Audio chiffré de bout en bout, effacé dès l'écoute ou après 24 h.
create table public.talkie_messages (
  seq bigint generated always as identity primary key,
  id uuid not null unique,
  from_id uuid not null references public.talkie_users on delete cascade,
  to_id uuid not null references public.talkie_users on delete cascade,
  -- Un appareil a commencé à le recevoir.
  received boolean not null default false,
  -- Déjà joué tout seul par un iPhone verrouillé : personne n'a peut-être entendu.
  played boolean not null default false,
  created_at timestamptz not null default now()
);
create table public.talkie_chunks (
  message_id uuid not null references public.talkie_messages (id) on delete cascade,
  index int not null check (index >= 0),
  audio text not null,
  last boolean not null,
  primary key (message_id, index)
);
create index on public.talkie_messages (to_id, seq);
create index on public.talkie_messages (created_at);

alter table public.talkie_users enable row level security;
alter table public.talkie_devices enable row level security;
alter table public.talkie_links enable row level security;
alter table public.talkie_messages enable row level security;
alter table public.talkie_chunks enable row level security;
