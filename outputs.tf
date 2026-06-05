output "vm_public_ip" {
  description = "Public IP of the VM — SSH with your private key"
  value       = azurerm_public_ip.vm.ip_address
}

output "ssh_command" {
  value = "ssh -i <path-to-private-key> ivansto@${azurerm_public_ip.vm.ip_address}"
}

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

    CLEANUP — AI Foundry adds entries to vault-test-subscription.
    After terraform destroy you can remove them from the portal if needed.
  EOT
}
