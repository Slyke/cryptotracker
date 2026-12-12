CREATE INDEX IF NOT EXISTS jobs_recent_completed_idx
ON jobs(completed_at_ms DESC, id)
WHERE status = 'completed';

CREATE INDEX IF NOT EXISTS jobs_address_progress_idx
ON jobs(resource_key, status, updated_at_ms DESC)
WHERE job_type = 'address.sync';
