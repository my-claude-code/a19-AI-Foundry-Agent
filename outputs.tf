output "openai_endpoint" {
  value = azurerm_cognitive_account.openai.endpoint
}

output "function_app_name" {
  value = azurerm_linux_function_app.fn.name
}

output "ACTION_REQUIRED" {
  value = <<-EOT
    Run deploy.sh to create the agent and deploy the function code:
      bash deploy.sh

    Then call it:
      curl -X POST "https://fn-agent-a19-ivansto.azurewebsites.net/api/run-agent?code=<KEY>" \
           -H "Content-Type: application/json" \
           -d '{"message": "create a new user on the server"}'

    CLEANUP — after terraform destroy, purge the soft-deleted Key Vault created by AI Foundry:
      az keyvault list-deleted --query "[].name" -o table
      az keyvault purge --name <vault-name>
  EOT
}
