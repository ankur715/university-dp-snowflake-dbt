-- Every section's instructor allocation weights must sum to exactly 1.0 (no double counting).
select section_id, sum(allocation_weight) as total_weight
from {{ ref('bridge_section_instructor') }}
group by section_id
having abs(sum(allocation_weight) - 1) > 0.0001
