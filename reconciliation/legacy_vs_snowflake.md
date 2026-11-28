# Legacy vs Snowflake reconciliation

Computed 2026-11-28T16:17:20Z. **14 match, 6 explained, 0 mismatch.**

| metric | dimension | legacy | snowflake | diff | expected_diff | status |
|---|---|---|---|---|---|---|
| row_count | fact_enrollment | 17594 | 17481 | 113 | 113 | EXPLAINED |
| row_count | dim_student_current | 2000 | 2000 | 0 | 0 | MATCH |
| enrollment_rows | FA2025 | 5105 | 5075 | 30 | 30 | EXPLAINED |
| student_headcount | FA2025 | 1331 | 1331 | 0 | 0 | MATCH |
| total_credits_attempted | FA2025 | 13759 | 13759 | 0 | 0 | MATCH |
| total_credits_earned | FA2025 | 12450 | 12450 | 0 | 0 | MATCH |
| total_gpa_credits | FA2025 | 12954 | 12954 | 0 | 0 | MATCH |
| total_grade_points | FA2025 | 37758 | 37724.10 | 33.90 | 33.90 | EXPLAINED |
| enrollment_rows | FA2026 | 6607 | 6561 | 46 | 46 | EXPLAINED |
| student_headcount | FA2026 | 1715 | 1715 | 0 | 0 | MATCH |
| total_credits_attempted | FA2026 | 17310 | 17310 | 0 | 0 | MATCH |
| total_credits_earned | FA2026 | 0 | 0 | 0 | 0 | MATCH |
| total_gpa_credits | FA2026 | 0 | 0 | 0 | 0 | MATCH |
| total_grade_points | FA2026 | 0 | 0 | 0 | 0 | MATCH |
| enrollment_rows | SP2026 | 5882 | 5845 | 37 | 37 | EXPLAINED |
| student_headcount | SP2026 | 1545 | 1545 | 0 | 0 | MATCH |
| total_credits_attempted | SP2026 | 15438 | 15438 | 0 | 0 | MATCH |
| total_credits_earned | SP2026 | 13977 | 13977 | 0 | 0 | MATCH |
| total_gpa_credits | SP2026 | 14637 | 14637 | 0 | 0 | MATCH |
| total_grade_points | SP2026 | 41955.10 | 41935.20 | 19.90 | 19.90 | EXPLAINED |

**Explained differences** (expected size measured from the source each run):

- R1: legacy keeps both enrollment_ids of a drop+re-enrol pair; new grain is student x section
- R2: legacy uses grades.grade_points (~1% wrong); new derives points from the letter
