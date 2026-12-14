variable "ec2_public_key" {
  description = "Clave SSH pública del laboratorio. Vacía para omitir EC2."
  type        = string
  default     = ""
}

resource "aws_key_pair" "lab" {
  count      = var.ec2_public_key != "" ? 1 : 0
  key_name   = "floci-lab"
  public_key = var.ec2_public_key
}

resource "aws_instance" "lab" {
  count         = var.ec2_public_key != "" ? 1 : 0
  ami           = "ami-ubuntu2404-amd64"
  instance_type = "t3.micro"
  subnet_id     = aws_subnet.lab["us-east-1a"].id
  key_name      = aws_key_pair.lab[0].key_name
  tags          = { Name = "floci-lab" }
}

output "ec2_instance_id" {
  value = try(aws_instance.lab[0].id, null)
}
