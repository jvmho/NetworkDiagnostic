## NetworkDiagnostic

A lightweight Bash script for automated network health monitoring that measures download speed, ping metrics, jitter, and Wi-Fi signal strength.

## 🚀 Features

* Speed testing: Measures download speed using iperf3 over multiple backup ports.
* Latency metrics: Calculates minimum, maximum, and exact jitter using fping for Google and Yandex DNS.
* Wi-Fi diagnostics: Captures current SSID and signal strength via nmcli.
* Automated logging: Saves timestamped results into structured daily log files.

## 🛠️ Prerequisites

Ensure you have the following packages installed on your Linux system:

sudo apt update
sudo apt install iperf3 fping jq network-manager

## 📦 Installation & Usage

   1. Clone the repository:
   
   git clone https://github.com
   cd netcheck
   
   2. Make the script executable:
   
   chmod +x netcheck.sh
   
   3. Run the script:
   
   ./netcheck.sh
   
   
## 📊 Output Format

Logs are automatically stored in $HOME/logs/network/YYYY-MM-DD.log. The output format looks like this:

```
-== [2026-07-22 | 15:30:00] ==-
[Ping]      
Google      	min=12.4    	max=18.2    	jitter=1.45
Yandex      	min=8.1     	max=11.3    	jitter=0.85
[Wi-Fi]     
Interface   	ssid=Home_Network       	signal=88%
[Stats]     
Network     	speed=94.50 Mb/s
-================================-
```

## ⏱️ Automation (Optional)

To run this monitor automatically every 15 minutes, add it to your crontab:

crontab -e

Add the following line:

*/15 * * * * /path/to/your/netcheck.sh

------------------------------

If you need help with setting up custom target hosts or configuring automated email alerts when the connection drops, let me know!

