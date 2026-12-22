# Restore drills

Every Sunday and Wednesday, a complete copy of production is built from the latest backup, checked and destroyed. Each successful drill adds a line here. A failed or missing drill sends an alert instead.

- **Data lost** is the age of the backup: what would be gone if the database itself were deleted. For smaller accidents, point-in-time recovery loses minutes.
- **Time to restore** runs from finding the backup to a working, checked site.

| When (UTC) | Data lost | Time to restore | App version |
|---|---|---|---|
