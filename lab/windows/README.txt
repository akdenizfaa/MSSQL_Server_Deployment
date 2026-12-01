SQL LAB scripts (LAB ONLY). Run from an elevated PowerShell. Forward slashes work: E:/Script.ps1

LABDC01   1) E:/Set-LabHost.ps1 -ComputerName LABDC01 -IPAddress 192.168.100.10 -DnsServer 192.168.100.2
          2) E:/Install-LabDC.ps1                 (asks ONE password: Administrator + DSRM)
          3) E:/Initialize-LabDomain.ps1          (asks svc_ansible password)
SQLTSTN01 1) E:/Set-LabHost.ps1 -ComputerName SQLTSTN01 -IPAddress 192.168.100.21 -DnsServer 192.168.100.10 -JoinDomain lab.internal
          2) E:/Enable-LabManagement.ps1          (logon as LAB\Administrator)
