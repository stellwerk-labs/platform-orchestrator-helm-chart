locals {
  output_schema = {
    type = "object"
    properties = {
      test_value = {
        description = "Test value"
        type        = "string"
      }
    }
  }
}

resource "platform-orchestrator_resource_type" "test" {
  id                      = var.resource_type_id
  description             = "Test type"
  output_schema           = jsonencode(local.output_schema)
  is_developer_accessible = true
}

resource "platform-orchestrator_module_catalogue_entry" "test" {
  id            = var.module_id
  resource_type = platform-orchestrator_resource_type.test.id
}

resource "platform-orchestrator_module_version" "test" {
  module_id         = platform-orchestrator_module_catalogue_entry.test.id
  semantic_version  = "1.0.0"
  lifecycle_status  = "default"
  transition_reason = "First version"
  definition = jsonencode({
    module_source      = "inline"
    module_source_code = <<-EOT
      output "test_value" {
        value = "hello-world"
      }

      output "platform_orchestrator_metadata" {
        value = {
          Test-Value = "hello-metadata"
        }
      }
    EOT
    module_params      = {}
    module_inputs      = {}
    provider_mapping   = {}
    dependencies       = {}
    coprovisioned      = []
    output_schema      = local.output_schema
  })
}

resource "platform-orchestrator_module_rule" "test" {
  module_id = platform-orchestrator_module_version.test.module_id
}
