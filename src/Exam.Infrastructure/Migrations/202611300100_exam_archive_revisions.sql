-- Keep the overwrite token outside the portable archive so installing an old
-- copy cannot restore an old token. Independent connections can update separate
-- counters while students in the same exam are submitting at the same time.
CREATE TABLE exam.exam_archive_revisions (
    exam_id text NOT NULL,
    bucket smallint NOT NULL,
    revision bigint NOT NULL,
    last_writer xid8 NOT NULL,
    PRIMARY KEY (exam_id, bucket)
);
INSERT INTO exam.exam_archive_revisions (exam_id, bucket, revision, last_writer)
SELECT c.exam_id, 0, c.version + COALESCE(v.stream_revision, 0) + 1, pg_current_xact_id()
FROM exam.exam_catalog c LEFT JOIN exam.version_streams v USING (exam_id);

CREATE FUNCTION exam.advance_exam_archive_revision() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
    ids text[];
    receipt jsonb;
BEGIN
    CASE TG_ARGV[0]
        WHEN 'exam' THEN ids := ARRAY[OLD.exam_id, NEW.exam_id];
        WHEN 'sessions' THEN ids := OLD.exam_ids || NEW.exam_ids;
        WHEN 'participation' THEN
            SELECT array_agg(exam_id) INTO ids FROM exam.participations
            WHERE participation_id = ANY(ARRAY[OLD.participation_id, NEW.participation_id]);
        WHEN 'submission' THEN
            SELECT array_agg(exam_id) INTO ids FROM exam.final_submissions
            WHERE submission_id = ANY(ARRAY[OLD.submission_id, NEW.submission_id]);
        WHEN 'command' THEN
            SELECT array_agg(exam_id) INTO ids FROM exam.command_events WHERE event_id = ANY(ARRAY[OLD.event_id, NEW.event_id]);
        WHEN 'roster' THEN
            SELECT array_agg(substr(scope, 7)) INTO ids FROM unnest(ARRAY[OLD.scope, NEW.scope]) s(scope)
            WHERE starts_with(scope, 'roster:');
        WHEN 'receipt' THEN
            -- Match the same exam and participation identity fields as the portable archive.
            receipt := jsonb_build_array(OLD.response_json, NEW.response_json);
            SELECT array_agg(id) INTO ids FROM (
                SELECT jsonb_array_elements_text(jsonb_path_query_array(receipt, '$.**.examId') ||
                                                 jsonb_path_query_array(receipt, '$.**.ExamId')) AS id
                UNION
                SELECT p.exam_id FROM exam.participations p WHERE p.participation_id IN (
                    SELECT jsonb_array_elements_text(jsonb_path_query_array(receipt, '$.**.participationId') ||
                                                     jsonb_path_query_array(receipt, '$.**.ParticipationId')))
            ) touched;
    END CASE;
    INSERT INTO exam.exam_archive_revisions AS r (exam_id, bucket, revision, last_writer)
    SELECT DISTINCT id, (pg_backend_pid() % 32)::smallint, 1, pg_current_xact_id()
    FROM unnest(ids) AS u(id) WHERE id IS NOT NULL ORDER BY id
    ON CONFLICT (exam_id, bucket) DO UPDATE
    SET revision = r.revision + 1, last_writer = EXCLUDED.last_writer
    WHERE r.last_writer <> EXCLUDED.last_writer;
    RETURN NULL;
END;
$$;

DO $$
DECLARE
    item record;
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ('exam', ARRAY['exam_entry_access','candidate_roster_entries','exam_archive_device_history','entry_preparations',
            'participations','exam_archive_pending_device_conflicts','participation_progress','final_submissions','grading_results',
            'focus_loss_events','version_streams','version_events','version_state','student_exam_metadata','student_exam_instructions',
            'exam_catalog','exam_catalog_hiding','roster_heads','command_events','progress_idempotency','submission_idempotency',
            'paper_materials','collection_completion_events','actual_roster_versions','collection_pending_checks',
            'versioned_resources','exam_archive_origins','device_presence']),
        ('sessions', ARRAY['student_sessions']),
        ('participation', ARRAY['participation_device_conflicts','device_decision_audits']),
        ('submission', ARRAY['grading_outbox']),
        ('command', ARRAY['command_acknowledgement_requests']),
        ('roster', ARRAY['administration_requests']),
        ('receipt', ARRAY['participation_idempotency','version_idempotency','student_metadata_idempotency','exam_catalog_idempotency'])
    ) AS groups(kind, tables) CROSS JOIN LATERAL unnest(tables) AS t(tab)
    LOOP
        EXECUTE format('CREATE TRIGGER archive_revision_change AFTER INSERT OR UPDATE OR DELETE ON exam.%I
            FOR EACH ROW EXECUTE FUNCTION exam.advance_exam_archive_revision(%L)', item.tab, item.kind);
    END LOOP;
END;
$$;

ALTER TABLE exam.exam_archive_imports ADD COLUMN expected_target_version bigint;
