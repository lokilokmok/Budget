-- Paiements Apple Pay → appli (à exécuter une fois, après supabase_schema.sql)
-- Le raccourci iPhone envoie montant + commerçant avec un code secret.
-- Le code ne permet QUE d'ajouter une dépense au foyer : il ne donne aucun accès en lecture.
create extension if not exists pgcrypto with schema extensions;

create table if not exists public.quick_tokens (
  token_hash text primary key,
  household_id uuid not null references public.households on delete cascade,
  who text not null default 'commun',
  created_by uuid references auth.users on delete set null,
  created_at timestamptz not null default now()
);
alter table public.quick_tokens enable row level security;
drop policy if exists qt_read on public.quick_tokens;
drop policy if exists qt_del on public.quick_tokens;
create policy qt_read on public.quick_tokens for select to authenticated using (public.is_member(household_id));
create policy qt_del on public.quick_tokens for delete to authenticated using (public.is_member(household_id));

-- Crée un code pour une personne du foyer. Le code en clair n'est renvoyé qu'une fois ; seule son empreinte est stockée.
create or replace function public.create_quick_token(p_who text)
returns text language plpgsql security definer set search_path = ''
as $$
declare h uuid; t text;
begin
  select m.household_id into h from public.members m where m.user_id = (select auth.uid()) order by m.created_at limit 1;
  if h is null then raise exception 'no household'; end if;
  if p_who not in ('p1','p2','commun') then raise exception 'bad person'; end if;
  t := encode(extensions.gen_random_bytes(24), 'hex');
  insert into public.quick_tokens (token_hash, household_id, who, created_by)
  values (encode(extensions.digest(t, 'sha256'), 'hex'), h, p_who, (select auth.uid()));
  return t;
end $$;
revoke all on function public.create_quick_token(text) from public, anon;
grant execute on function public.create_quick_token(text) to authenticated;

-- Appelée par le raccourci (clé publishable + code secret). Ajoute une dépense, rien d'autre.
create or replace function public.add_quick_op(p_token text, p_amount text, p_merchant text default '', p_card text default '')
returns boolean language plpgsql security definer set search_path = ''
as $$
declare q record; a text; v numeric; new_id text; d date := (now() at time zone 'Europe/Paris')::date;
begin
  if p_token is null or length(p_token) < 40 then return false; end if;
  select * into q from public.quick_tokens where token_hash = encode(extensions.digest(p_token, 'sha256'), 'hex');
  if not found then return false; end if;
  a := regexp_replace(coalesce(p_amount, ''), '[^0-9,.]', '', 'g');
  if position(',' in a) > 0 and position('.' in a) > 0 then a := replace(a, '.', ''); end if;
  a := replace(a, ',', '.');
  begin v := round(abs(a::numeric), 2); exception when others then return false; end;
  if v <= 0 or v > 100000 then return false; end if;
  if (select count(*) from public.ops o where o.household_id = q.household_id and o.data->>'src' = 'applepay' and o.updated_at > now() - interval '1 day') >= 200 then return false; end if;
  new_id := 'ap-' || encode(extensions.gen_random_bytes(6), 'hex');
  insert into public.ops (household_id, id, data) values (q.household_id, new_id, jsonb_build_object(
    'id', new_id, 'date', to_char(d, 'YYYY-MM-DD'),
    'label', left(coalesce(nullif(btrim(p_merchant), ''), 'Paiement Apple Pay'), 80),
    'amount', v, 'flow', 'out', 'cat', null, 'who', q.who, 'src', 'applepay',
    'card', left(coalesce(p_card, ''), 40), 't', (extract(epoch from now()) * 1000)::bigint));
  return true;
end $$;
revoke all on function public.add_quick_op(text, text, text, text) from public;
grant execute on function public.add_quick_op(text, text, text, text) to anon, authenticated;
