terraform {
  required_providers {
    yandex = {
      source  = "yandex-cloud/yandex"
    }
  }
}

provider "yandex" {
  zone = var.zone
}

resource "yandex_vpc_network" "app_net" {
  name = "app-network"
}

resource "yandex_vpc_subnet" "app_subnet" {
  name           = "app-subnet"
  zone           = var.zone
  network_id     = yandex_vpc_network.app_net.id
  v4_cidr_blocks = ["10.10.0.0/24"]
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
    memory = 4
  }

  boot_disk {
    initialize_params {
      image_id = var.image_id
      size     = 20
    }
  }

  network_interface {
    subnet_id = yandex_vpc_subnet.app_subnet.id
    nat       = true
  }

  metadata = {
    ssh-keys = "ubuntu:${file(var.ssh_public_key_path)}"
  }

  service_account_id = yandex_iam_service_account.builder_sa.id

  connection {
    type        = "ssh"
    user        = "ubuntu"
    private_key = file(var.ssh_private_key_path)
    host        = self.network_interface[0].nat_ip_address
  }

  provisioner "remote-exec" {
    inline = [
      # Установка Docker, Maven, Git, JDK
      "sudo apt-get update -y",
      "sudo apt-get install -y docker.io maven git openjdk-17-jdk",
      "sudo systemctl start docker",
      "sudo systemctl enable docker",
      "sudo usermod -aG docker ubuntu",

      "sudo rm -rf /opt/app && sudo git clone https://github.com/sivajavatechie/JenkinsWar /opt/app",
      "cd /opt/app && sudo mvn package -DskipTests",

      "sudo tee /opt/app/Dockerfile <<'EOF'\nFROM tomcat:9-jdk17\nCOPY target/JenkinsWar.war /usr/local/tomcat/webapps/\nEOF",

      "sudo docker build -t cr.yandex/${yandex_container_registry.app_registry.id}/jenkins-war:latest /opt/app",

      "curl -sSL https://storage.yandexcloud.net/yandexcloud-yc/install.sh | bash",
      "export PATH=$PATH:/home/ubuntu/yandex-cloud/bin",
      "yc config set folder-id ${var.folder_id}",
      "yc iam create-token | sudo docker login --username iam --password-stdin cr.yandex",

      "sudo docker push cr.yandex/${yandex_container_registry.app_registry.id}/jenkins-war:latest"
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
    memory = 4
  }

  boot_disk {
    initialize_params {
      image_id = var.image_id
      size     = 20
    }
  }

  network_interface {
    subnet_id = yandex_vpc_subnet.app_subnet.id
    nat       = true
  }

  metadata = {
    ssh-keys = "ubuntu:${file(var.ssh_public_key_path)}"
  }

  service_account_id = yandex_iam_service_account.prod_sa.id

  connection {
    type        = "ssh"
    user        = "ubuntu"
    private_key = file(var.ssh_private_key_path)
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
      "sudo docker pull cr.yandex/${yandex_container_registry.app_registry.id}/jenkins-war:latest",

      "sudo docker run -d --name jenkins-war -p 8080:8080 --restart unless-stopped cr.yandex/${yandex_container_registry.app_registry.id}/jenkins-war:latest"
    ]
  }
}