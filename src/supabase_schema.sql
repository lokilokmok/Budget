-- Budget du foyer : schéma partagé (un foyer = plusieurs comptes)
create table public.households (
  id uuid primary key default gen_random_uuid(),
  created_at timestamptz not null default now()
);
create table public.members (
  household_id uuid not null references public.households on delete cascade,
  user_id uuid not null references auth.users on delete cascade,
  email text,
  created_at timestamptz not null default now(),
  primary key (household_id, user_id)
);
create index members_user_idx on public.members (user_id);
create table public.invites (
  household_id uuid not null references public.households on delete cascade,
  email text not null,
  created_at timestamptz not null default now(),
  primary key (household_id, email)
);
create index invites_email_idx on public.invites (lower(email));
create table public.meta (
  household_id uuid primary key references public.households on delete cascade,
  data jsonb not null default '{}'::jsonb,
  updated_at timestamptz not null default now()
);
create table public.ops (
  household_id uuid not null references public.households on delete cascade,
  id text not null,
  data jsonb not null,
  deleted boolean not null default false,
  updated_at timestamptz not null default now(),
  primary key (household_id, id)
);
create index ops_household_updated_idx on public.ops (household_id, updated_at);

alter table public.households enable row level security;
alter table public.members enable row level security;
alter table public.invites enable row level security;
alter table public.meta enable row level security;
alter table public.ops enable row level security;

create or replace function public.is_member(h uuid)
returns boolean language sql stable security definer set search_path = ''
as $$ select exists (select 1 from public.members m where m.household_id = h and m.user_id = (select auth.uid())) $$;
revoke execute on function public.is_member(uuid) from public, anon;
grant execute on function public.is_member(uuid) to authenticated;

create policy households_read on public.households for select to authenticated using (public.is_member(id));
create policy members_read on public.members for select to authenticated using (public.is_member(household_id));
create policy invites_read on public.invites for select to authenticated using (public.is_member(household_id));
create policy invites_add on public.invites for insert to authenticated with check (public.is_member(household_id));
create policy invites_del on public.invites for delete to authenticated using (public.is_member(household_id));
create policy meta_all on public.meta for all to authenticated using (public.is_member(household_id)) with check (public.is_member(household_id));
create policy ops_all on public.ops for all to authenticated using (public.is_member(household_id)) with check (public.is_member(household_id));

-- Rejoint le foyer qui a invité cet e-mail, sinon crée un nouveau foyer.
create or replace function public.ensure_household()
returns uuid language plpgsql security definer set search_path = ''
as $$
declare
  uid uuid := (select auth.uid());
  e text := lower(coalesce((select auth.jwt()) ->> 'email', ''));
  h uuid;
begin
  if uid is null then raise exception 'not authenticated'; end if;
  select m.household_id into h from public.members m where m.user_id = uid order by m.created_at limit 1;
  if h is not null then return h; end if;
  select i.household_id into h from public.invites i where lower(i.email) = e order by i.created_at limit 1;
  if h is null then
    insert into public.households default values returning id into h;
  end if;
  insert into public.members (household_id, user_id, email) values (h, uid, e) on conflict do nothing;
  delete from public.invites where lower(email) = e;
  return h;
end $$;
revoke execute on function public.ensure_household() from public, anon;
grant execute on function public.ensure_household() to authenticated;

alter publication supabase_realtime add table public.ops, public.meta;
-- Droits d'accès aux tables pour les utilisateurs connectés.
-- Les règles de sécurité (RLS) continuent de limiter chacun aux données de son foyer.
grant usage on schema public to authenticated;
grant select, insert, update, delete on public.ops, public.meta, public.invites to authenticated;
grant select on public.households, public.members to authenticated;
do $$ begin
  if to_regclass('public.quick_tokens') is not null then
    execute 'grant select, delete on public.quick_tokens to authenticated';
  end if;
end $$;
-- Les visiteurs non connectés (anon) n'ont aucun droit sur les tables.
revoke all on public.ops, public.meta, public.invites, public.households, public.members from anon;
