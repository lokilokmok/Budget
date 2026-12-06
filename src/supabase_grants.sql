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
