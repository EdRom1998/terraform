terraform {
  required_providers {
    yandex = {
      source  = "yandex-cloud/yandex"
      version = ">= 0.47.0"
    }
  }
}

provider "yandex" {
  zone = var.zone
}

data "yandex_vpc_network" "default" {
  name = "default"
}

data "yandex_vpc_subnet" "default" {
  name = "default-ru-central1-d"
}

data "yandex_compute_image" "ubuntu" {
  family = "ubuntu-2204-lts"
}

resource "yandex_container_registry" "app_registry" {
  name      = "java-app-registry"
  folder_id = var.folder_id
}

resource "yandex_iam_service_account" "builder_sa" {
  name      = "builder-sa"
  folder_id = var.folder_id
}

resource "yandex_resourcemanager_folder_iam_member" "builder_pusher" {
  folder_id = var.folder_id
  role      = "container-registry.images.pusher"
  member    = "serviceAccount:${yandex_iam_service_account.builder_sa.id}"
}

resource "yandex_iam_service_account" "prod_sa" {
  name      = "prod-sa"
  folder_id = var.folder_id
}

resource "yandex_resourcemanager_folder_iam_member" "prod_puller" {
  folder_id = var.folder_id
  role      = "container-registry.images.puller"
  member    = "serviceAccount:${yandex_iam_service_account.prod_sa.id}"
}

resource "yandex_compute_instance" "build_node" {
  name        = "build-node"
  platform_id = "standard-v3"
  zone        = var.zone

  resources {
    cores  = 2
    memory = 2
  }

  boot_disk {
    initialize_params {
      image_id = data.yandex_compute_image.ubuntu.id
      size     = 10
    }
  }

  network_interface {
    subnet_id = data.yandex_vpc_subnet.default.id
    nat       = true
  }

  metadata = {
    ssh-keys = "ubuntu:${file("~/.ssh/prod.pub")}"
  }

  service_account_id = yandex_iam_service_account.builder_sa.id

  connection {
    type        = "ssh"
    user        = "ubuntu"
    private_key = file("~/.ssh/prod")
    host        = self.network_interface[0].nat_ip_address
  }

  provisioner "remote-exec" {
    inline = [
      "sudo apt-get update -y",
      "sudo apt-get install -y docker.io maven git openjdk-11-jdk",
      "sudo systemctl start docker",
      "sudo systemctl enable docker",
      "sudo usermod -aG docker ubuntu",

      "sudo rm -rf /opt/app && sudo git clone https://github.com/sivajavatechie/JenkinsWar /opt/app",
      "cd /opt/app && sudo mvn package -DskipTests",

      "sudo tee /opt/app/Dockerfile <<'EOF'\nFROM tomcat:9-jdk11\nCOPY target/JenkinsWar.war /usr/local/tomcat/webapps/\nEOF",

      "sudo docker build -t cr.yandex/${yandex_container_registry.app_registry.id}/file-war:latest /opt/app",

      "curl -sSL https://storage.yandexcloud.net/yandexcloud-yc/install.sh | bash",
      "export PATH=$PATH:/home/ubuntu/yandex-cloud/bin",
      "yc config set folder-id ${var.folder_id}",
      "yc iam create-token | sudo docker login --username iam --password-stdin cr.yandex",

      "sudo docker push cr.yandex/${yandex_container_registry.app_registry.id}/file-war:latest"
    ]
  }
}

resource "yandex_compute_instance" "prod_node" {
  name        = "prod-node"
  platform_id = "standard-v3"
  zone        = var.zone

  depends_on = [yandex_compute_instance.build_node]

  resources {
    cores  = 2
    memory = 2
  }

  boot_disk {
    initialize_params {
      image_id = data.yandex_compute_image.ubuntu.id
      size     = 10
    }
  }

  network_interface {
    subnet_id = data.yandex_vpc_subnet.default.id
    nat       = true
  }

  metadata = {
    ssh-keys = "ubuntu:${file("~/.ssh/prod.pub")}"
  }

  service_account_id = yandex_iam_service_account.prod_sa.id

  connection {
    type        = "ssh"
    user        = "ubuntu"
    private_key = file("~/.ssh/prod")
    host        = self.network_interface[0].nat_ip_address
  }

  provisioner "remote-exec" {
    inline = [
      "sudo apt-get update -y",
      "sudo apt-get install -y docker.io",
      "sudo systemctl start docker",
      "sudo systemctl enable docker",

      "curl -sSL https://storage.yandexcloud.net/yandexcloud-yc/install.sh | bash",
      "export PATH=$PATH:/home/ubuntu/yandex-cloud/bin",
      "yc config set folder-id ${var.folder_id}",

      "yc iam create-token | sudo docker login --username iam --password-stdin cr.yandex",
      "sudo docker pull cr.yandex/${yandex_container_registry.app_registry.id}/file-war:latest",

      "sudo docker run -d --name jenkins-war -p 8080:8080 --restart unless-stopped cr.yandex/${yandex_container_registry.app_registry.id}/file-war:latest"
    ]
  }
}
