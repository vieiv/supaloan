-- 그 지점은 뭐래? schema — paste into Supabase SQL editor

create table reports (
  id uuid primary key default gen_random_uuid(),
  created_at timestamptz not null default now(),
  bank text not null,
  branch text not null,
  outcome text not null check (outcome in ('승인','한도축소','거절','보류')),
  tags text[] not null default '{}',
  detail text
);

alter table reports enable row level security;
create policy "anyone reads" on reports for select using (true);
create policy "anyone inserts" on reports for insert with check (true);
-- v2 anti-abuse: enable anonymous sign-ins in Auth settings, then replace the
-- insert policy with: with check (auth.uid() is not null)

alter publication supabase_realtime add table reports;

create view branch_conflicts as
select bank, tag,
  array_agg(distinct branch || ' → ' || outcome) as what_they_said,
  count(*) as report_count
from reports, lateral unnest(tags) as tag
where created_at > now() - interval '90 days'
group by bank, tag
having count(distinct outcome) > 1 and count(*) >= 2;

-- API role access (needed when the table is created via SQL)
grant usage on schema public to anon, authenticated;
grant select, insert on public.reports to anon, authenticated;
grant select on public.branch_conflicts to anon, authenticated;

-- v1.1: loan type
alter table public.reports add column if not exists loan_type text not null default '전세'
  check (loan_type in ('전세','주담대','신용'));

-- ===================== v2: anonymous auth, rate limit, takedowns =====================
-- Requires: Auth → Providers → Anonymous sign-ins enabled.
alter table reports add column if not exists user_id uuid default auth.uid();
update reports set user_id = '00000000-0000-4000-8000-000000000001' where user_id is null; -- backfill legacy rows
alter table reports add column if not exists hidden boolean not null default false;

create table if not exists flags (
  id uuid primary key default gen_random_uuid(),
  created_at timestamptz not null default now(),
  report_id uuid not null references reports(id),
  user_id uuid not null default auth.uid(),
  reason text check (char_length(reason) <= 200),
  unique (report_id, user_id)
);
alter table flags enable row level security;
create policy "authed flag" on flags for insert
  with check (auth.uid() is not null and user_id = auth.uid());
grant insert on flags to anon, authenticated;

create index if not exists reports_tags_gin on reports using gin (tags);
create index if not exists reports_created_at on reports (created_at desc);

drop view if exists branch_conflicts;
create view branch_conflicts with (security_invoker = on) as
select bank, loan_type, tag,
  array_agg(distinct branch || ' → ' || outcome) as what_they_said,
  count(distinct user_id) as reporters,
  count(*) as report_count
from reports, lateral unnest(tags) as tag
where created_at > now() - interval '90 days' and not hidden
group by bank, loan_type, tag
having count(distinct outcome) > 1 and count(distinct user_id) >= 2;
grant select on branch_conflicts to anon, authenticated;

-- lock writes to anonymous-auth sessions (apply after the client signs in anonymously)
alter table public.reports alter column user_id set not null;
drop policy if exists "anyone inserts" on public.reports;
drop policy if exists "authed inserts" on public.reports;
create policy "authed inserts" on public.reports for insert
  with check (auth.uid() is not null and user_id = auth.uid());
create or replace function public.enforce_report_limit() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if (select count(*) from public.reports
      where user_id = new.user_id
      and created_at > now() - interval '1 day') >= 3 then
    raise exception 'daily report limit reached';
  end if;
  new.branch := trim(regexp_replace(new.branch, '(지점|점)$', ''));
  new.detail := left(new.detail, 300);
  return new;
end $$;
drop trigger if exists report_limit on public.reports;
create trigger report_limit before insert on public.reports
  for each row execute function public.enforce_report_limit();
alter table public.reports drop constraint if exists detail_len;
alter table public.reports add constraint detail_len check (char_length(detail) <= 300);
-- To hide a report: update reports set hidden = true where id = '...';  Review: select * from flags order by created_at desc;
