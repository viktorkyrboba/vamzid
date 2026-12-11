-- =====================================================================
-- FCE B2 Prep — админ-панель: ученики, их результаты и управление аккаунтами
-- Запускается после subscriptions.sql. Можно запускать повторно.
-- =====================================================================

-- Список учеников с краткой статистикой
create or replace function public.admin_students(p_login text, p_password text)
returns json
language plpgsql
security definer
set search_path = public
as $$
begin
  if not public._admin_ok(p_login, p_password) then raise exception 'bad_credentials'; end if;
  return coalesce((
    select json_agg(row_to_json(x) order by x.last_activity desc nulls last, x.created_at desc)
    from (
      select p.id, p.email, p.first_name, p.last_name, p.role, p.exam_date, p.target_score, p.created_at,
             p.last_city, p.last_country, p.last_seen_at,
             exists (select 1 from public.subscriptions s where s.email = lower(p.email)) as subscribed,
             (select count(*) from public.attempts a where a.user_id = p.id) as attempts,
             (select count(distinct a.slug) from public.attempts a where a.user_id = p.id) as tasks_done,
             (select coalesce(sum(a.correct), 0) from public.attempts a where a.user_id = p.id and a.kind = 'quiz' and a.total > 0) as correct,
             (select coalesce(sum(a.total), 0) from public.attempts a where a.user_id = p.id and a.kind = 'quiz' and a.total > 0) as total,
             (select count(*) from public.attempts a where a.user_id = p.id and a.kind = 'writing') as essays,
             (select max(a.created_at) from public.attempts a where a.user_id = p.id) as last_activity
      from public.profiles p
    ) x), '[]'::json);
end $$;

-- Один ученик: профиль, все попытки (с текстами эссе) и проверки преподавателя
create or replace function public.admin_student(p_login text, p_password text, p_id uuid)
returns json
language plpgsql
security definer
set search_path = public
as $$
begin
  if not public._admin_ok(p_login, p_password) then raise exception 'bad_credentials'; end if;
  return (
    select json_build_object(
      'profile', row_to_json(p),
      'subscribed', exists (select 1 from public.subscriptions s where s.email = lower(p.email)),
      'attempts', coalesce((select json_agg(row_to_json(a) order by a.created_at desc) from public.attempts a where a.user_id = p.id), '[]'::json),
      'reviews', coalesce((
        select json_agg(row_to_json(r))
        from public.essay_reviews r join public.attempts a on a.id = r.attempt_id
        where a.user_id = p.id), '[]'::json)
    )
    from public.profiles p where p.id = p_id
  );
end $$;

-- Изменить данные ученика: имя, фамилия, роль, целевой балл
create or replace function public.admin_update_student(
  p_login text, p_password text, p_id uuid,
  p_first_name text, p_last_name text, p_role text, p_target_score int
)
returns boolean
language plpgsql
security definer
set search_path = public
as $$
begin
  if not public._admin_ok(p_login, p_password) then raise exception 'bad_credentials'; end if;
  if p_role not in ('student', 'teacher') then raise exception 'bad_role'; end if;
  update public.profiles
     set first_name = coalesce(p_first_name, first_name),
         last_name = coalesce(p_last_name, last_name),
         role = p_role,
         target_score = p_target_score
   where id = p_id;
  return found;
end $$;

-- Подписка без ключа (включить / выключить)
create or replace function public.admin_set_subscription(p_login text, p_password text, p_email text, p_on boolean)
returns boolean
language plpgsql
security definer
set search_path = public
as $$
declare v_email text := lower(trim(coalesce(p_email, '')));
begin
  if not public._admin_ok(p_login, p_password) then raise exception 'bad_credentials'; end if;
  if v_email = '' then return false; end if;
  if p_on then
    insert into public.subscriptions (email) values (v_email) on conflict (email) do nothing;
  else
    delete from public.subscriptions where email = v_email;
  end if;
  return true;
end $$;

-- Стереть все результаты ученика (аккаунт остаётся)
create or replace function public.admin_clear_attempts(p_login text, p_password text, p_id uuid)
returns int
language plpgsql
security definer
set search_path = public
as $$
declare n int;
begin
  if not public._admin_ok(p_login, p_password) then raise exception 'bad_credentials'; end if;
  delete from public.attempts where user_id = p_id;
  get diagnostics n = row_count;
  return n;
end $$;

-- Удалить аккаунт целиком: вход, профиль, результаты, эссе. Необратимо.
create or replace function public.admin_delete_student(p_login text, p_password text, p_id uuid)
returns text
language plpgsql
security definer
set search_path = public, auth
as $$
declare v_email text;
begin
  if not public._admin_ok(p_login, p_password) then raise exception 'bad_credentials'; end if;
  if exists (select 1 from public.essay_reviews where teacher_id = p_id) then return 'has_reviews'; end if;
  select lower(email) into v_email from public.profiles where id = p_id;
  delete from public.subscriptions where email = v_email;
  delete from auth.users where id = p_id;
  if not found then return 'not_found'; end if;
  return 'ok';
end $$;

grant execute on function public.admin_students(text, text) to anon, authenticated;
grant execute on function public.admin_student(text, text, uuid) to anon, authenticated;
grant execute on function public.admin_update_student(text, text, uuid, text, text, text, int) to anon, authenticated;
grant execute on function public.admin_set_subscription(text, text, text, boolean) to anon, authenticated;
grant execute on function public.admin_clear_attempts(text, text, uuid) to anon, authenticated;
grant execute on function public.admin_delete_student(text, text, uuid) to anon, authenticated;
