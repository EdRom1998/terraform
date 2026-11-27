variable "folder_id" {
  type = string
}

variable "zone" {
  type = string
  default = "ru-central1-d"
}

variable "ssh_public_key_path" {
  type = string
  default = "~/.ssh/prod.pub"
}

variable "ssh_private_key_path" {
  type = string
  default = "~/.ssh/prod"
}

variable "image_id" {
  type = string
}