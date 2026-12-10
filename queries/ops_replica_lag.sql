-- name: Replica lag (ops)
-- owner: analyst
-- answers: How far behind the primary is the replica Metabase reads from?
-- note: On the replica this shows the delay. On a primary or a dev database it returns 0.
SELECT
    CASE
        WHEN pg_is_in_recovery()
            THEN coalesce(round(extract(EPOCH FROM now() - pg_last_xact_replay_timestamp())), 0)
        ELSE 0
    END AS "Replica lag (seconds)";
