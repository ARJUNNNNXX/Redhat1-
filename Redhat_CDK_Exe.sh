#!/bin/bash
# ============================================================
# Redhat CDK Exe
# ============================================================

echo "============================================================"
echo "         Redhat CDK Exe - Starting Setup"
echo "============================================================"

# --------------------
# Step 1: Generate Key Pair
# --------------------
echo ""
echo "Step 1: Generating Key Pair..."
rm -f ~/MyRedHatKey.pem ~/MyRedHatKey.pub ~/MyRedHatKey.ppk
openssl genrsa -out ~/MyRedHatKey.pem 2048 2>/dev/null
chmod 400 ~/MyRedHatKey.pem
ssh-keygen -y -f ~/MyRedHatKey.pem > ~/MyRedHatKey.pub
echo "✅ PEM key created."

# --------------------
# Step 2: Convert PEM to PPK
# --------------------
echo ""
echo "Step 2: Converting PEM to PPK..."
pip3 install cryptography -q

python3 - << 'PYEOF'
import struct, hashlib, base64, hmac, os
from cryptography.hazmat.primitives.serialization import load_pem_private_key
from cryptography.hazmat.backends import default_backend

pem = os.path.expanduser("~/MyRedHatKey.pem")
ppk = os.path.expanduser("~/MyRedHatKey.ppk")

with open(pem, "rb") as f:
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

pub  = sshstr("ssh-rsa") + mpint(p.e) + mpint(p.n)
priv = mpint(n.d) + mpint(n.p) + mpint(n.q) + mpint(n.u)

mac_key  = hashlib.sha1(b"putty-private-key-file-mac-key").digest()
mac_data = sshstr("ssh-rsa")+sshstr("none")+sshstr("MyRedHatKey")+sshstr(pub)+sshstr(priv)
mac      = hmac.new(mac_key, mac_data, hashlib.sha1).hexdigest()

def b64l(d):
    b = base64.b64encode(d).decode()
    return '\n'.join(b[i:i+64] for i in range(0,len(b),64))

pub64  = b64l(pub)
priv64 = b64l(priv)

with open(ppk,"w") as f:
    f.write("PuTTY-User-Key-File-2: ssh-rsa\n")
    f.write("Encryption: none\n")
    f.write("Comment: MyRedHatKey\n")
    f.write(f"Public-Lines: {pub64.count(chr(10))+1}\n{pub64}\n")
    f.write(f"Private-Lines: {priv64.count(chr(10))+1}\n{priv64}\n")
    f.write(f"Private-MAC: {mac}\n")

print("✅ PPK file created!")
PYEOF

# --------------------
# Step 3: Import Key to AWS
# --------------------
echo ""
echo "Step 3: Importing Key to AWS..."
aws ec2 delete-key-pair --key-name MyRedHatKey 2>/dev/null
aws ec2 import-key-pair \
  --key-name MyRedHatKey \
  --public-key-material fileb://~/MyRedHatKey.pub
echo "✅ Key imported to AWS."

# --------------------
# Step 4: Security Group
# --------------------
echo ""
echo "Step 4: Creating Security Group..."
OLD_SG=$(aws ec2 describe-security-groups \
  --group-names RedHatSG \
  --query 'SecurityGroups[0].GroupId' \
  --output text 2>/dev/null)
if [ "$OLD_SG" != "None" ] && [ -n "$OLD_SG" ]; then
  aws ec2 delete-security-group --group-id $OLD_SG 2>/dev/null
  sleep 5
fi
SG_ID=$(aws ec2 create-security-group \
  --group-name RedHatSG \
  --description "RedHat SG" \
  --query 'GroupId' --output text)
aws ec2 authorize-security-group-ingress --group-id $SG_ID --protocol tcp --port 22   --cidr 0.0.0.0/0
aws ec2 authorize-security-group-ingress --group-id $SG_ID --protocol tcp --port 80   --cidr 0.0.0.0/0
aws ec2 authorize-security-group-ingress --group-id $SG_ID --protocol tcp --port 8080 --cidr 0.0.0.0/0
echo "✅ Security group created: $SG_ID"

# --------------------
# Step 5: User Data (Apache + Tomcat)
# --------------------
echo ""
echo "Step 5: Creating install script..."
cat > ~/userdata.sh << 'UDEOF'
#!/bin/bash
yum update -y
yum install -y httpd java-11-openjdk
systemctl start httpd
systemctl enable httpd
useradd -m -U -d /opt/tomcat -s /bin/false tomcat
cd /tmp
wget -q https://dlcdn.apache.org/tomcat/tomcat-10/v10.1.20/bin/apache-tomcat-10.1.20.tar.gz
tar -xf apache-tomcat-10.1.20.tar.gz
mv apache-tomcat-10.1.20 /opt/tomcat/latest
chown -R tomcat: /opt/tomcat
chmod +x /opt/tomcat/latest/bin/*.sh
cat > /etc/systemd/system/tomcat.service << 'EOF'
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
EOF
systemctl daemon-reload
systemctl start tomcat
systemctl enable tomcat
UDEOF
echo "✅ Install script ready."

# --------------------
# Step 6: Launch EC2
# --------------------
echo ""
echo "Step 6: Launching EC2 Instance..."
AMI_ID=$(aws ec2 describe-images \
  --owners 309956199498 \
  --filters "Name=name,Values=RHEL-9*" "Name=architecture,Values=x86_64" "Name=state,Values=available" \
  --query 'sort_by(Images, &CreationDate)[-1].ImageId' \
  --output text)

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

echo "✅ Instance launched: $INSTANCE_ID"
echo "   Waiting 30 seconds for public IP..."
sleep 30

PUBLIC_IP=$(aws ec2 describe-instances \
  --instance-ids $INSTANCE_ID \
  --query 'Reservations[*].Instances[*].PublicIpAddress' \
  --output text)

# --------------------
# Step 7: Download PPK via Actions Menu
# --------------------
echo ""
echo "============================================================"
echo "✅ Redhat CDK Exe - Setup Complete!"
echo ""
echo "📌 Instance ID : $INSTANCE_ID"
echo "🌐 Public IP   : $PUBLIC_IP"
echo ""
echo "🔗 Apache      : http://$PUBLIC_IP"
echo "🔗 Tomcat      : http://$PUBLIC_IP:8080"
echo ""
echo "📥 TO DOWNLOAD YOUR PPK KEY:"
echo "   1. Click Actions (top right of CloudShell)"
echo "   2. Click 'Download file'"
echo "   3. Paste this path:"
echo "      /home/cloudshell-user/MyRedHatKey.ppk"
echo "   4. Click Download"
echo ""
echo "🖥️  PuTTY Login:"
echo "   Host     : $PUBLIC_IP"
echo "   Port     : 22"
echo "   Username : ec2-user"
echo "   Key      : MyRedHatKey.ppk"
echo ""
echo "⚠️  Wait 3-5 mins for Apache & Tomcat to finish installing."
echo "============================================================"
