{#
    Deterministic BIGINT surrogate key (see shared/MART_SPEC.md, "Surrogate keys").
    first 15 hex chars of md5(concat_ws('|', parts)) read as a hex number -> 0 .. 2^60-1,
    so it fits a signed BIGINT on every platform and never collides with the unknown key (-1).
    Nulls become '~' so (1, null) and (null, 1) hash differently.

    Usage: {{ key_hash(['student_id', 'section_id']) }}
#}
{% macro key_hash(columns) -%}
    to_number(
        upper(substr(md5(concat_ws('|'
            {%- for col in columns %}, coalesce(cast({{ col }} as varchar), '~'){% endfor -%}
        )), 1, 15)),
        'XXXXXXXXXXXXXXX'
    )
{%- endmacro %}
