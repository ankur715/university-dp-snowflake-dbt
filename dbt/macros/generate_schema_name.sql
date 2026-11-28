{#
    prod (target.name == 'prod'): use the custom schema as-is  -> marts, staging, ...
    anything else (dev, ci):      prefix with the target schema -> dbt_dev_marts, ci_pr_12_marts
    This keeps developer and CI builds fully isolated from production objects.
#}
{% macro generate_schema_name(custom_schema_name, node) -%}
    {%- set default_schema = target.schema -%}
    {%- if custom_schema_name is none -%}
        {{ default_schema }}
    {%- elif target.name == 'prod' -%}
        {{ custom_schema_name | trim }}
    {%- else -%}
        {{ default_schema }}_{{ custom_schema_name | trim }}
    {%- endif -%}
{%- endmacro %}
