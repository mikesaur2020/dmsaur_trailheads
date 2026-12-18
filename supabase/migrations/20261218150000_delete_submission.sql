-- DMSaur Trailheads — admin Delete capability.
--
-- ADDITIVE ONLY. Adds ONE moderator-gated SECURITY DEFINER function,
-- delete_submission(), that permanently removes a submission from the private
-- queue and — if it had been published — its public idea too, so the idea also
-- leaves the live site. It logs an audit event in moderation_events (the content
-- is gone; the event records who/when). It does NOT modify any existing object:
-- reject_submission()/approve_submission()/publish_submission() are unchanged,
-- and no Data API role gains a DELETE grant on any table.
--
-- Security model (same as 20260814161023_moderation.sql): authorization =
-- membership in public.moderators, checked by public.is_moderator(). The function
-- uses empty search_path + fully-qualified objects, self-denies for non-moderators,
-- and grants EXECUTE only to authenticated.
--
-- Deletion is a HARD delete and is not reversible. FK behavior relied on:
--   * moderation_events.submission_id -> idea_submissions(id) ON DELETE SET NULL
--     (the audit row survives; its submission_id is nulled when the row is gone)
--   * idea_submissions.published_idea_id -> ideas(id) ON DELETE SET NULL
--   * idea_signals / idea_status_events -> ideas(id) ON DELETE CASCADE
--     (removed automatically when the public idea is deleted)
--
-- Runs in ONE transaction.

begin;

create function public.delete_submission(p_submission_id uuid)
  returns void
  language plpgsql
  security definer
  set search_path = ''
  as $$
  declare
    v_published_idea_id uuid;
  begin
    if not public.is_moderator() then
      raise exception 'delete_submission: not authorized'
        using errcode = 'insufficient_privilege';
    end if;

    -- Confirm it exists and capture any linked published idea.
    select published_idea_id
      into v_published_idea_id
      from public.idea_submissions
      where id = p_submission_id;

    if not found then
      raise exception 'delete_submission: submission % not found', p_submission_id
        using errcode = 'invalid_parameter_value';
    end if;

    -- Audit first (the FK to the submission is still valid at this point; the
    -- row's submission_id is set NULL automatically when the submission is gone).
    insert into public.moderation_events (submission_id, action, note, actor)
      values (
        p_submission_id,
        'deleted',
        'deleted submission ' || p_submission_id::text,
        (select auth.uid())
      );

    -- If it had been published, remove the public idea so it also leaves the
    -- live site (cascades its signals/status-events; nulls this submission's link).
    if v_published_idea_id is not null then
      delete from public.ideas where id = v_published_idea_id;
    end if;

    -- Hard-delete the submission itself.
    delete from public.idea_submissions where id = p_submission_id;
  end
  $$;
revoke execute on function public.delete_submission(uuid) from public;
grant execute on function public.delete_submission(uuid) to authenticated;

commit;
