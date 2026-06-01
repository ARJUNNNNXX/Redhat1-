#!/bin/bash
# ============================================================
# Redhat CDK Exe
# AWS EC2 - RedHat with Apache Tomcat & Apache Web Server
# Version 5 - Built-in PEM to PPK Conversion (No PuTTY needed)
# Run this script in AWS CloudShell
# ============================================================

# --------------------
# Step 1: Generate RSA Key Pair using OpenSSL
# --------------------
echo "Generating RSA key pair..."

rm -f ~/MyRedHatKey.pem ~/MyRedHatKey.pub ~/MyRedHatKey.ppk

openssl genrsa -out ~/MyRedHatKey.pem 2048
chmod 400 ~/MyRedHatKey.pem
ssh-keygen -y -f ~/MyRedHatKey.pem > ~/MyRedHatKey.pub

echo "PEM key created: ~/MyRedHatKey.pem"

# --------------------
# Step 2: Convert PEM to PPK using Python
# --------------------
echo "Installing cryptography library..."
pip3 install cryptography -q

echo "Converting PEM to PPK..."
python3 << 'EOF'
import struct, hashlib, base64, hmac, os

pem_file = os.path.expanduser("~/MyRedHatKey.pem")
ppk_file = os.path.expanduser("~/MyRedHatKey.ppk")

from cryptography.hazmat.primitives.serialization import load_pem_private_key
from cryptography.hazmat.backends import default_backend

with open(pem_file, "rb") as f:
    key = load_pem_private_key(f.read(), password=None, backend=default_backend())

n = key.private_numbers()
p = n.public_numbers

def mpint(v):
    b = v.to_bytes((v.bit_length()+7)//8,'big')
    if b[0]&0x80: b=b'\x00'+b
    return struct.pack(">I",len(b))+b

def sshstr(s):
    if isinstance(s,str): s=s.encode()
    return struct.pack(">I",len(s))+s

pub = sshstr("ssh-rsa")+mpint(p.e)+mpint(p.n)
priv = mpint(n.d)+mpint(n.p)+mpint(n.q)+mpint(n.u)

mac_key = hashlib.sha1(b"putty-private-key-file-mac-key").digest()
mac_data = sshstr("ssh-rsa")+sshstr("none")+sshstr("MyRedHatKey")+sshstr(pub)+sshstr(priv)
mac = hmac.new(mac_key, mac_data, hashlib.sha1).hexdigest()

def b64lines(d):
    b = base64.b64encode(d).decode()
    return '\n'.join(b[i:i+64] for i in range(0,len(b),64))

pub64=b64lines(pub)
priv64=b64lines(priv)

with open(ppk_file,"w") as f:
    f.write("PuTTY-User-Key-File-2: ssh-rsa\n")
    f.write("Encryption: none\n")
    f.write("Comment: MyRedHatKey\n")
    f.write(f"Public-Lines: {pub64.count(chr(10))+1}\n{pub64}\n")
    f.write(f"Private-Lines: {priv64.count(chr(10))+1}\n{priv64}\n")
    f.write(f"Private-MAC: {mac}\n")

print("PPK created successfully!")
EOF

echo "PPK file created: ~/MyRedHatKey.ppk"

# --------------------
# Step 3: Import Public Key to AWS
# --------------------
echo "Importing key pair into AWS..."
aws ec2 delete-key-pair --key-name MyRedHatKey 2>/dev/null

aws ec2 import-key-pair \
  --key-name MyRedHatKey \
  --public-key-material fileb://~/MyRedHatKey.pub

echo "Key pair imported: MyRedHatKey"

# --------------------
# Step 4: Create Security Group
# --------------------
echo "Setting up security group..."

OLD_SG=$(aws ec2 describe-security-groups \
  --group-names RedHatSG \
  --query 'SecurityGroups[0].GroupId' \
  --output text 2>/dev/null)

if [ "$OLD_SG" != "None" ] && [ -n "$OLD_SG" ]; then
  aws ec2 delete-security-group --group-id $OLD_SG 2>/dev/null
  sleep 5
  echo "Old security group removed."
fi

SG_ID=$(aws ec2 create-security-group \
  --group-name RedHatSG \
  --description "Security group for RedHat with Tomcat and Apache" \
  --query 'GroupId' --output text)

# Allow SSH (port 22)
aws ec2 authorize-security-group-ingress \
  --group-id $SG_ID --protocol tcp --port 22 --cidr 0.0.0.0/0

# Allow HTTP (port 80)
aws ec2 authorize-security-group-ingress \
  --group-id $SG_ID --protocol tcp --port 80 --cidr 0.0.0.0/0

# Allow Tomcat (port 8080)
aws ec2 authorize-security-group-ingress \
  --group-id $SG_ID --protocol tcp --port 8080 --cidr 0.0.0.0/0

echo "Security group created: $SG_ID"

# --------------------
# Step 5: Create User Data Script
# --------------------
echo "Creating user data script..."
cat > ~/userdata.sh << 'UDEOF'
#!/bin/bash
yum update -y

# Install Apache Web Server
yum install -y httpd
systemctl start httpd
systemctl enable httpd

# Install Java (required for Tomcat)
yum install -y java-11-openjdk

# Install Tomcat
useradd -m -U -d /opt/tomcat -s /bin/false tomcat
cd /tmp
wget https://dlcdn.apache.org/tomcat/tomcat-10/v10.1.20/bin/apache-tomcat-10.1.20.tar.gz
tar -xf apache-tomcat-10.1.20.tar.gz
mv apache-tomcat-10.1.20 /opt/tomcat/latest
chown -R tomcat: /opt/tomcat
chmod +x /opt/tomcat/latest/bin/*.sh

# Create Tomcat systemd service
cat > /etc/systemd/system/tomcat.service << 'TOMCAT'
[Unit]
Description=Tomcat 10
After=network.target

[Service]
Type=forking
User=tomcat
Group=tomcat
Environment="JAVA_HOME=/usr/lib/jvm/java-11-openjdk"
Environment="CATALINA_HOME=/opt/tomcat/latest"
ExecStart=/opt/tomcat/latest/bin/startup.sh
ExecStop=/opt/tomcat/latest/bin/shutdown.sh
Restart=on-failure

[Install]
WantedBy=multi-user.target
TOMCAT

systemctl daemon-reload
systemctl start tomcat
systemctl enable tomcat
UDEOF

echo "User data script created."

# --------------------
# Step 6: Get Latest RHEL 9 AMI
# --------------------
echo "Fetching latest RHEL 9 AMI ID..."
AMI_ID=$(aws ec2 describe-images \
  --owners 309956199498 \
  --filters "Name=name,Values=RHEL-9*" \
             "Name=architecture,Values=x86_64" \
             "Name=state,Values=available" \
  --query 'sort_by(Images, &CreationDate)[-1].ImageId' \
  --output text)

echo "AMI ID: $AMI_ID"

# --------------------
# Step 7: Launch EC2 Instance
# --------------------
echo "Launching EC2 instance..."
INSTANCE_ID=$(aws ec2 run-instances \
  --image-id $AMI_ID \
  --instance-type t2.micro \
  --key-name MyRedHatKey \
  --security-group-ids $SG_ID \
  --user-data file://~/userdata.sh \
  --tag-specifications 'ResourceType=instance,Tags=[{Key=Name,Value=Redhat CDK Exe}]' \
  --count 1 \
  --query 'Instances[0].InstanceId' \
  --output text)

echo "Instance ID: $INSTANCE_ID"
echo "Waiting for instance to get public IP..."
sleep 30

# --------------------
# Step 8: Get Public IP
# --------------------
PUBLIC_IP=$(aws ec2 describe-instances \
  --instance-ids $INSTANCE_ID \
  --query 'Reservations[*].Instances[*].PublicIpAddress' \
  --output text)

# --------------------
# Step 9: Download PPK file automatically
# --------------------
echo "Downloading PPK file to your PC..."
cloudshell download-file ~/MyRedHatKey.ppk

echo ""
echo "============================================================"
echo "✅ Redhat CDK Exe - Setup Complete!"
echo ""
echo "📌 Instance ID : $INSTANCE_ID"
echo "🌐 Public IP   : $PUBLIC_IP"
echo ""
echo "🔗 Apache Web Server : http://$PUBLIC_IP"
echo "🔗 Apache Tomcat     : http://$PUBLIC_IP:8080"
echo ""
echo "🔑 PPK Key downloaded: MyRedHatKey.ppk"
echo ""
echo "📌 PuTTY Connection Details:"
echo "   Host     : $PUBLIC_IP"
echo "   Port     : 22"
echo "   Username : ec2-user"
echo "   Auth     : MyRedHatKey.ppk"
echo ""
echo "⚠️  Wait 3-5 minutes for Apache & Tomcat to finish installing."
echo "============================================================"
