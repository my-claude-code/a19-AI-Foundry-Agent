terraform {
  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.0"
    }
  }
}

provider "azurerm" {
  features {}
}

data "azurerm_client_config" "current" {}

# ── Existing VM resource group (where a18-vm lives) ───────────────────────────
data "azurerm_resource_group" "vm_rg" {
  name = "my-vm-rg"
}

# ── Dedicated Key Vault for AI Foundry (destroyed with the resource group) ───
resource "azurerm_key_vault" "foundry" {
  name                     = "kv-foundry-a19-ivansto"
  location                 = azurerm_resource_group.rg.location
  resource_group_name      = azurerm_resource_group.rg.name
  tenant_id                = data.azurerm_client_config.current.tenant_id
  sku_name                 = "standard"
  purge_protection_enabled = false

  access_policy {
    tenant_id = data.azurerm_client_config.current.tenant_id
    object_id = data.azurerm_client_config.current.object_id

    key_permissions         = ["Get", "List", "Create", "Delete", "Purge"]
    secret_permissions      = ["Get", "List", "Set", "Delete", "Purge"]
    certificate_permissions = ["Get", "List", "Create", "Delete", "Purge"]
  }
}

# ── Resource Group ────────────────────────────────────────────────────────────
resource "azurerm_resource_group" "rg" {
  name     = "rg-a19-agent"
  location = var.location
}

# ── Storage Account for AI Foundry Hub ───────────────────────────────────────
resource "azurerm_storage_account" "foundry" {
  name                     = "stfoundrya19ivansto"
  resource_group_name      = azurerm_resource_group.rg.name
  location                 = azurerm_resource_group.rg.location
  account_tier             = "Standard"
  account_replication_type = "LRS"
}

# ── Azure OpenAI ──────────────────────────────────────────────────────────────
resource "azurerm_cognitive_account" "openai" {
  name                = "openai-a19-ivansto"
  location            = azurerm_resource_group.rg.location
  resource_group_name = azurerm_resource_group.rg.name
  kind                = "OpenAI"
  sku_name            = "S0"
}

# ── GPT-4o deployment ─────────────────────────────────────────────────────────
resource "azurerm_cognitive_deployment" "gpt4o" {
  name                 = "gpt-4o"
  cognitive_account_id = azurerm_cognitive_account.openai.id

  model {
    format  = "OpenAI"
    name    = "gpt-4o"
    version = "2024-11-20"
  }

  sku {
    name     = "GlobalStandard"
    capacity = 10
  }
}

# ── AI Foundry Hub ────────────────────────────────────────────────────────────
resource "azurerm_ai_foundry" "hub" {
  name                = "hub-a19-ivansto"
  location            = azurerm_resource_group.rg.location
  resource_group_name = azurerm_resource_group.rg.name
  storage_account_id  = azurerm_storage_account.foundry.id
  key_vault_id        = azurerm_key_vault.foundry.id

  identity {
    type = "SystemAssigned"
  }
}

# ── AI Foundry Project ────────────────────────────────────────────────────────
resource "azurerm_ai_foundry_project" "project" {
  name               = "project-a19"
  location           = azurerm_resource_group.rg.location
  ai_services_hub_id = azurerm_ai_foundry.hub.id

  identity {
    type = "SystemAssigned"
  }
}

# ── Storage Account for Function App ─────────────────────────────────────────
resource "azurerm_storage_account" "fn" {
  name                     = "stagenta19ivansto"
  resource_group_name      = azurerm_resource_group.rg.name
  location                 = azurerm_resource_group.rg.location
  account_tier             = "Standard"
  account_replication_type = "LRS"
}

# ── Consumption Plan ──────────────────────────────────────────────────────────
resource "azurerm_service_plan" "fn" {
  name                = "plan-a19-agent"
  resource_group_name = azurerm_resource_group.rg.name
  location            = azurerm_resource_group.rg.location
  os_type             = "Linux"
  sku_name            = "Y1"
}

# ── Function App ──────────────────────────────────────────────────────────────
resource "azurerm_linux_function_app" "fn" {
  name                       = "fn-agent-a19-ivansto"
  resource_group_name        = azurerm_resource_group.rg.name
  location                   = azurerm_resource_group.rg.location
  storage_account_name       = azurerm_storage_account.fn.name
  storage_account_access_key = azurerm_storage_account.fn.primary_access_key
  service_plan_id            = azurerm_service_plan.fn.id

  identity {
    type = "SystemAssigned"
  }

  site_config {
    application_stack {
      python_version = "3.11"
    }
  }

  app_settings = {
    "FUNCTIONS_WORKER_RUNTIME" = "python"
    "OPENAI_ENDPOINT"          = azurerm_cognitive_account.openai.endpoint
    "OPENAI_DEPLOYMENT"        = azurerm_cognitive_deployment.gpt4o.name
    "VM_RESOURCE_GROUP"        = "my-vm-rg"
    "VM_NAME"                  = "a18-vm"
    "SUBSCRIPTION_ID"          = data.azurerm_client_config.current.subscription_id
    "AGENT_ID"                 = ""
  }
}

# ── Grant Function App managed identity access to Azure OpenAI ───────────────
resource "azurerm_role_assignment" "fn_openai" {
  scope                = azurerm_cognitive_account.openai.id
  role_definition_name = "Cognitive Services OpenAI User"
  principal_id         = azurerm_linux_function_app.fn.identity[0].principal_id
}

# ── Grant Function App managed identity Contributor on VM resource group ──────
resource "azurerm_role_assignment" "fn_vm" {
  scope                = data.azurerm_resource_group.vm_rg.id
  role_definition_name = "Contributor"
  principal_id         = azurerm_linux_function_app.fn.identity[0].principal_id
}
