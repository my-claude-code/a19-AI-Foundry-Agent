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

# ── SSH public key from Key Vault ────────────────────────────────────────────
data "azurerm_key_vault" "main_kv" {
  name                = "vault-test-subscription"
  resource_group_name = "Vault_RG"
}

data "azurerm_key_vault_secret" "ssh_public_key" {
  name         = "azure-rsa-public"
  key_vault_id = data.azurerm_key_vault.main_kv.id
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

# ── VNet + Subnet for VM ─────────────────────────────────────────────────────
resource "azurerm_virtual_network" "vnet" {
  name                = "vnet-a19"
  location            = azurerm_resource_group.rg.location
  resource_group_name = azurerm_resource_group.rg.name
  address_space       = ["10.0.0.0/16"]
}

resource "azurerm_subnet" "vm" {
  name                 = "subnet-vm"
  resource_group_name  = azurerm_resource_group.rg.name
  virtual_network_name = azurerm_virtual_network.vnet.name
  address_prefixes     = ["10.0.1.0/24"]
}

# ── NSG: SSH only ─────────────────────────────────────────────────────────────
resource "azurerm_network_security_group" "vm" {
  name                = "nsg-a19-vm"
  location            = azurerm_resource_group.rg.location
  resource_group_name = azurerm_resource_group.rg.name

  security_rule {
    name                       = "allow-ssh"
    priority                   = 100
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = "22"
    source_address_prefix      = "*"
    destination_address_prefix = "*"
  }
}

resource "azurerm_public_ip" "vm" {
  name                = "pip-a19-vm"
  location            = azurerm_resource_group.rg.location
  resource_group_name = azurerm_resource_group.rg.name
  allocation_method   = "Static"
  sku                 = "Standard"
}

resource "azurerm_network_interface" "vm" {
  name                = "nic-a19-vm"
  location            = azurerm_resource_group.rg.location
  resource_group_name = azurerm_resource_group.rg.name

  ip_configuration {
    name                          = "ipconfig"
    subnet_id                     = azurerm_subnet.vm.id
    private_ip_address_allocation = "Dynamic"
    public_ip_address_id          = azurerm_public_ip.vm.id
  }
}

resource "azurerm_network_interface_security_group_association" "vm" {
  network_interface_id      = azurerm_network_interface.vm.id
  network_security_group_id = azurerm_network_security_group.vm.id
}

# ── VM (SSH cert auth, 3 scripts deployed via cloud-init) ─────────────────────
resource "azurerm_linux_virtual_machine" "vm" {
  name                            = "a19-vm"
  location                        = azurerm_resource_group.rg.location
  resource_group_name             = azurerm_resource_group.rg.name
  size                            = var.vm_size
  admin_username                  = "ivansto"
  disable_password_authentication = true
  network_interface_ids           = [azurerm_network_interface.vm.id]

  admin_ssh_key {
    username   = "ivansto"
    public_key = data.azurerm_key_vault_secret.ssh_public_key.value
  }

  custom_data = base64encode(file("${path.module}/scripts/setup.sh"))

  os_disk {
    caching              = "ReadWrite"
    storage_account_type = "Standard_LRS"
  }

  source_image_reference {
    publisher = "Canonical"
    offer     = "0001-com-ubuntu-server-jammy"
    sku       = "22_04-lts-gen2"
    version   = "latest"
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
    "VM_RESOURCE_GROUP"        = azurerm_resource_group.rg.name
    "VM_NAME"                  = azurerm_linux_virtual_machine.vm.name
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

# ── Grant Function App managed identity Contributor on this resource group ────
resource "azurerm_role_assignment" "fn_vm" {
  scope                = azurerm_resource_group.rg.id
  role_definition_name = "Contributor"
  principal_id         = azurerm_linux_function_app.fn.identity[0].principal_id
}
