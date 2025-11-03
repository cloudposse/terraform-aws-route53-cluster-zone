locals {
  # Protect against module.this.enabled being "unknown" at plan time.
  # Terraform will treat this local as a static bool during planning.
  module_enabled             = try(module.this.enabled, false)

  enabled                    = local.module_enabled ? 1 : 0
  parent_zone_record_enabled = var.parent_zone_record_enabled && local.module_enabled ? 1 : 0
  zone_name                  = local.parent_zone_record_enabled == 1 ? var.zone_name : replace(var.zone_name, ".$${parent_zone_name}", "")

  # The SOA record should only be created when the zone is public (no VPC association).
  # When var.vpc_ids is empty, this indicates a public zone.
  soa_enabled                = (local.module_enabled && length(var.vpc_ids) == 0) ? true : false
}

data "aws_region" "default" {}

data "aws_route53_zone" "parent_zone" {
  count   = local.parent_zone_record_enabled
  zone_id = var.parent_zone_id
  name    = var.parent_zone_name
}

resource "aws_route53_zone" "default" {
  count = local.enabled

  # https://github.com/hashicorp/terraform/issues/26838#issuecomment-840022506
  name = replace(replace(replace(replace(replace(replace(replace(replace(replace(local.zone_name,
    "$${namespace}", module.this.namespace),
    "$${tenant}", module.this.tenant),
    "$${environment}", module.this.environment),
    "$${name}", module.this.name),
    "$${stage}", module.this.stage),
    "$${id}", module.this.id),
    "$${attributes}", join(module.this.delimiter, module.this.attributes)),
    "$${parent_zone_name}", coalesce(join("", data.aws_route53_zone.parent_zone.*.name), var.parent_zone_name, "none")),
    "$${region}", data.aws_region.default.region)

  # Associate the zone with all specified VPCs (private zones).
  # When var.vpc_ids is empty, this block will not render, resulting in a public zone.
  dynamic "vpc" {
    for_each = var.vpc_ids
    content {
      vpc_id = vpc.value
    }
  }

  tags = module.this.tags
}

resource "aws_route53_record" "ns" {
  count   = local.parent_zone_record_enabled
  zone_id = join("", data.aws_route53_zone.parent_zone.*.zone_id)
  name    = join("", aws_route53_zone.default.*.name)
  type    = "NS"
  ttl     = var.ns_record_ttl

  records = [
    aws_route53_zone.default[0].name_servers[0],
    aws_route53_zone.default[0].name_servers[1],
    aws_route53_zone.default[0].name_servers[2],
    aws_route53_zone.default[0].name_servers[3],
  ]
}

# -----------------------------------------------------------------------------
# SOA Record
# -----------------------------------------------------------------------------
# The SOA record is only created when the zone is public (no VPC association).
# Using a conditional map for for_each makes the resource plan-safe and prevents
# Route53 API errors by creating the record only when soa_enabled is true.
# -----------------------------------------------------------------------------
resource "aws_route53_record" "soa" {
  for_each = local.soa_enabled ? { "soa" = true } : {}

  allow_overwrite = true
  zone_id         = aws_route53_zone.default[0].id
  name            = aws_route53_zone.default[0].name
  type            = "SOA"
  ttl             = var.soa_record_ttl

  # Create a valid record only if local.soa_enabled is true,
  # otherwise produce an empty record list (no-op)
  records = local.soa_enabled ? [
    format(
      "%s. awsdns-hostmaster.amazon.com. 1 7200 900 1209600 86400",
      aws_route53_zone.default[0].name_servers[0]
    )
  ] : []
}
