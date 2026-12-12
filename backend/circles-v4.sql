-- Shecurity circles, version 4 (2026-12-12): messages between people in each other's circle,
-- no two small circles with the same name, and invite links that say who invited you.
-- Run once in the Supabase SQL editor, after circles-v3.sql. Safe to run again.

-- ---------- messages ----------
-- One row per message, from one person to one person. Only the two of them can read it.
-- You can only write to someone who is in your circle (and so has you in hers).
-- A message "to everyone" or to a small circle is simply one row per person: replies come back privately.
create table if not exists public.messages (
  id uuid primary key default gen_random_uuid(),
  sender_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  recipient_id uuid not null references auth.users(id) on delete cascade,
  body text not null check (char_length(body) between 1 and 1000),
  created_at timestamptz not null default now(),
  read_at timestamptz
);
create index if not exists messages_recipient_idx on public.messages(recipient_id, created_at desc);
create index if not exists messages_sender_idx on public.messages(sender_id, created_at desc);
alter table public.messages enable row level security;

drop policy if exists "read own messages" on public.messages;
create policy "read own messages" on public.messages for select to authenticated
  using (sender_id = (select auth.uid()) or recipient_id = (select auth.uid()));
drop policy if exists "write to your circle" on public.messages;
create policy "write to your circle" on public.messages for insert to authenticated
  with check (sender_id = (select auth.uid()) and recipient_id <> (select auth.uid()) and private.shares_circle(recipient_id));
drop policy if exists "take back own message" on public.messages;
create policy "take back own message" on public.messages for delete to authenticated
  using (sender_id = (select auth.uid()));
-- nobody edits a message; "read" is set by the function below
revoke update on public.messages from authenticated, anon;
revoke all on public.messages from anon;

create or replace function private.messages_before_insert() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  new.created_at := now();
  new.read_at := null;
  new.body := trim(new.body);
  if (select count(*) from public.messages where sender_id = new.sender_id and created_at > now() - interval '1 minute') >= 200 then
    raise exception 'You''re sending a lot of messages. Wait a minute and try again.';
  end if;
  -- keep history short: messages older than 90 days go when she writes a new one
  delete from public.messages where sender_id = new.sender_id and created_at < now() - interval '90 days';
  return new;
end $$;
drop trigger if exists messages_before_insert on public.messages;
create trigger messages_before_insert before insert on public.messages for each row execute function private.messages_before_insert();

-- I've read everything this person sent me
create or replace function public.chat_read(p_from uuid) returns void
language sql security definer set search_path = '' as $$
  update public.messages set read_at = now()
  where recipient_id = auth.uid() and sender_id = p_from and read_at is null;
$$;
revoke all on function public.chat_read(uuid) from public, anon;
grant execute on function public.chat_read(uuid) to authenticated;

do $$ begin
  alter publication supabase_realtime add table public.messages;
exception when duplicate_object then null; end $$;

-- ---------- small circles: no two with the same name ----------
create or replace function public.create_circle(p_name text) returns public.circles
language plpgsql security definer set search_path = '' as $$
declare
  me uuid := auth.uid(); code text; c public.circles;
  alphabet text := 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
begin
  if me is null then raise exception 'not signed in'; end if;
  if coalesce(trim(p_name), '') = '' then raise exception 'Give your circle a name.'; end if;
  if exists (select 1 from public.circles where owner_id = me and not is_main and lower(name) = lower(left(trim(p_name), 40))) then
    raise exception 'You already have a circle with this name.';
  end if;
  if (select count(*) from public.circles where owner_id = me and not is_main) >= 10 then raise exception 'You can make up to 10 small circles'; end if;
  perform private.ensure_main(me);
  loop
    code := '';
    for i in 1..8 loop code := code || substr(alphabet, 1 + floor(random() * length(alphabet))::int, 1); end loop;
    exit when not exists (select 1 from public.circles where invite_code = code);
  end loop;
  insert into public.circles(name, owner_id, invite_code) values (left(trim(p_name), 40), me, code) returning * into c;
  insert into public.circle_members(circle_id, user_id) values (c.id, me);
  return c;
end $$;

create or replace function public.rename_circle(p_circle uuid, p_name text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if coalesce(trim(p_name), '') = '' then raise exception 'Give your circle a name.'; end if;
  if exists (select 1 from public.circles where owner_id = auth.uid() and not is_main and id <> p_circle and lower(name) = lower(left(trim(p_name), 40))) then
    raise exception 'You already have a circle with this name.';
  end if;
  update public.circles set name = left(trim(p_name), 40) where id = p_circle and owner_id = auth.uid() and not is_main;
  if not found then raise exception 'Only the person who made this circle can do this'; end if;
end $$;

-- ---------- invite links ----------
-- "Ava invited you" before she has an account: the first name behind a code, nothing else
grant execute on function public.invite_info(text) to anon;

-- for the push function (service role only): the people a message may be pushed to
create or replace function public.message_push(p_sender uuid, p_ids uuid[]) returns table (recipient_id uuid, body text)
language sql stable security definer set search_path = '' as $$
  select m.recipient_id, m.body from public.messages m
  where m.id = any(p_ids) and m.sender_id = p_sender and m.created_at > now() - interval '5 minutes' and m.read_at is null
    and exists (select 1 from public.circle_members b join public.circles o on o.id = b.circle_id
                where o.owner_id = p_sender and o.is_main and b.user_id = m.recipient_id);
$$;
revoke all on function public.message_push(uuid, uuid[]) from public, anon, authenticated;
grant execute on function public.message_push(uuid, uuid[]) to service_role;
