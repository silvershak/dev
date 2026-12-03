#requires -Version 5.1

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

[System.Windows.Forms.Application]::EnableVisualStyles()

function ConvertTo-SubnetMask {
    param([Parameter(Mandatory = $true)][ValidateRange(0, 32)][int]$PrefixLength)

    $octets = for ($index = 0; $index -lt 4; $index++) {
        $bitsInOctet = [Math]::Min(8, [Math]::Max(0, $PrefixLength - ($index * 8)))
        if ($bitsInOctet -eq 0) {
            0
        } else {
            [int](256 - [Math]::Pow(2, 8 - $bitsInOctet))
        }
    }

    return ($octets -join '.')
}

function ConvertTo-PrefixLength {
    param([Parameter(Mandatory = $true)][string]$SubnetMask)

    $parsedMask = $null
    if ($SubnetMask -notmatch '^(?:\d{1,3}\.){3}\d{1,3}$' -or
        -not [System.Net.IPAddress]::TryParse($SubnetMask, [ref]$parsedMask) -or
        $parsedMask.AddressFamily -ne [System.Net.Sockets.AddressFamily]::InterNetwork) {
        throw 'יש להזין מסכת רשת IPv4 תקינה.'
    }

    $binaryMask = ($parsedMask.GetAddressBytes() | ForEach-Object {
        [Convert]::ToString($_, 2).PadLeft(8, '0')
    }) -join ''

    if ($binaryMask -notmatch '^1*0*$') {
        throw 'במסכת הרשת ביטי הרשת חייבים להיות רציפים.'
    }

    return ([regex]::Matches($binaryMask, '1')).Count
}

function Test-IPv4Address {
    param([Parameter(Mandatory = $true)][string]$Address)

    $parsedAddress = $null
    return ($Address -match '^(?:\d{1,3}\.){3}\d{1,3}$' -and
        [System.Net.IPAddress]::TryParse($Address, [ref]$parsedAddress) -and
        $parsedAddress.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetwork)
}

function Test-InterfaceInternetAccess {
    param([Parameter(Mandatory = $true)][string]$IPAddress)

    $client = $null
    $asyncResult = $null
    try {
        $localAddress = [System.Net.IPAddress]::Parse($IPAddress)
        $client = New-Object System.Net.Sockets.TcpClient($localAddress.AddressFamily)
        $client.Client.Bind((New-Object System.Net.IPEndPoint($localAddress, 0)))
        $asyncResult = $client.BeginConnect('1.1.1.1', 443, $null, $null)
        if (-not $asyncResult.AsyncWaitHandle.WaitOne(1500, $false)) {
            return $false
        }

        $client.EndConnect($asyncResult)
        return $true
    } catch {
        return $false
    } finally {
        if ($null -ne $client) {
            $client.Close()
        }
        if ($null -ne $asyncResult) {
            $asyncResult.AsyncWaitHandle.Close()
        }
    }
}

function Get-SelectedInterfaceIndex {
    if ($networkGrid.SelectedRows.Count -eq 0) {
        return $null
    }

    return [int]$networkGrid.SelectedRows[0].Tag
}

function Update-NetworkList {
    $networkGrid.Rows.Clear()
    $statusLabel.Text = 'Reading network interface information...'
    $form.Refresh()

    try {
        $adapters = Get-NetAdapter -ErrorAction Stop | Sort-Object -Property ifIndex
        foreach ($adapter in $adapters) {
            $addresses = @(Get-NetIPAddress -InterfaceIndex $adapter.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue)
            $preferredAddress = $addresses | Where-Object { $_.IPAddress -notlike '169.254.*' } | Select-Object -First 1
            if ($null -eq $preferredAddress) {
                $preferredAddress = $addresses | Select-Object -First 1
            }

            $ipAddress = if ($null -ne $preferredAddress) { $preferredAddress.IPAddress } else { '—' }
            $subnetMask = if ($null -ne $preferredAddress) { ConvertTo-SubnetMask -PrefixLength $preferredAddress.PrefixLength } else { '—' }

            $defaultRoute = Get-NetRoute -InterfaceIndex $adapter.ifIndex -AddressFamily IPv4 `
                -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue |
                Sort-Object -Property RouteMetric | Select-Object -First 1
            $gateway = if ($null -ne $defaultRoute -and $defaultRoute.NextHop -ne '0.0.0.0') { $defaultRoute.NextHop } else { '' }

            $dnsConfiguration = Get-DnsClientServerAddress -InterfaceIndex $adapter.ifIndex `
                -AddressFamily IPv4 -ErrorAction SilentlyContinue
            $dnsServers = ($dnsConfiguration | ForEach-Object { $_.ServerAddresses } |
                Where-Object { $_ } | Select-Object -Unique) -join ', '
            if ([string]::IsNullOrWhiteSpace($dnsServers)) {
                $dnsServers = '—'
            }

            $ipInterface = Get-NetIPInterface -InterfaceIndex $adapter.ifIndex `
                -AddressFamily IPv4 -ErrorAction SilentlyContinue | Select-Object -First 1
            $addressMode = if ($null -ne $ipInterface -and $ipInterface.Dhcp -eq 'Enabled') { 'DHCP' } else { 'סטטי' }

            if ($adapter.Status -ne 'Up' -or $null -eq $preferredAddress) {
                $internetAccess = 'לא זמין'
            } elseif (Test-InterfaceInternetAccess -IPAddress $preferredAddress.IPAddress) {
                $internetAccess = 'כן'
            } else {
                $internetAccess = 'לא'
            }

            $displayState = switch ($adapter.Status) {
                'Up' { 'פעיל' }
                'Down' { 'לא פעיל' }
                'Disconnected' { 'מנותק' }
                'Disabled' { 'מושבת' }
                'Not Present' { 'אינו קיים' }
                'Unknown' { 'לא ידוע' }
                default { [string]$adapter.Status }
            }
            $rowIndex = $networkGrid.Rows.Add(
                $adapter.Name,
                $displayState,
                $ipAddress,
                $subnetMask,
                $gateway,
                $dnsServers,
                $addressMode,
                $internetAccess
            )
            $networkGrid.Rows[$rowIndex].Tag = $adapter.ifIndex
        }

        $statusLabel.Text = 'בחרו ממשק רשת כדי לערוך את הגדרות IPv4 ו-DNS שלו.'
        if ($networkGrid.Rows.Count -gt 0) {
            $networkGrid.Rows[0].Selected = $true
            Set-EditorFromSelection
        }
    } catch {
        $statusLabel.Text = 'לא ניתן לקרוא את פרטי ממשקי הרשת.'
        [void][System.Windows.Forms.MessageBox]::Show(
            "טעינת פרטי ממשקי הרשת נכשלה:`r`n$($_.Exception.Message)",
            'NetworkTools - שגיאת קריאה',
            [System.Windows.Forms.MessageBoxButtons]::OK,
            [System.Windows.Forms.MessageBoxIcon]::Error
        )
    }
}

function Set-EditorFromSelection {
    if ($networkGrid.SelectedRows.Count -eq 0) {
        return
    }

    $selectedRow = $networkGrid.SelectedRows[0]
    $ipAddressBox.Text = if ($selectedRow.Cells['IPAddress'].Value -eq '—') { '' } else { $selectedRow.Cells['IPAddress'].Value }
    $subnetMaskBox.Text = if ($selectedRow.Cells['SubnetMask'].Value -eq '—') { '' } else { $selectedRow.Cells['SubnetMask'].Value }
    $gatewayBox.Text = [string]$selectedRow.Cells['Gateway'].Value
    $dnsValue = [string]$selectedRow.Cells['DNS'].Value
    $dnsServersBox.Text = if ($dnsValue -eq '—') { '' } else { $dnsValue }
}

function Test-Administrator {
    $identity = [System.Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object System.Security.Principal.WindowsPrincipal($identity)
    if (-not $principal.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)) {
        [void][System.Windows.Forms.MessageBox]::Show(
            'כדי לשנות הגדרות רשת יש להפעיל את NetworkTools כמנהל מערכת. לצפייה בפרטים אין צורך בהרשאות מנהל.',
            'נדרשות הרשאות מנהל',
            [System.Windows.Forms.MessageBoxButtons]::OK,
            [System.Windows.Forms.MessageBoxIcon]::Warning
        )
        return $false
    }

    return $true
}

function Confirm-NetworkChange {
    param([Parameter(Mandatory = $true)][string]$Message)

    return ([System.Windows.Forms.MessageBox]::Show(
        $Message,
        'אישור שינוי הגדרות רשת',
        [System.Windows.Forms.MessageBoxButtons]::YesNo,
        [System.Windows.Forms.MessageBoxIcon]::Warning
    ) -eq [System.Windows.Forms.DialogResult]::Yes)
}

function Show-ChangeError {
    param([Parameter(Mandatory = $true)][string]$Operation, [Parameter(Mandatory = $true)][string]$ErrorMessage)

    $statusLabel.Text = "$Operation נכשל. רעננו כדי לראות את ההגדרות הנוכחיות."
    [void][System.Windows.Forms.MessageBox]::Show(
        "$Operation נכשל:`r`n$ErrorMessage`r`n`r`nייתכן שהממשק השתנה באופן חלקי. רעננו ובדקו את ההגדרות.",
        'NetworkTools - שגיאה בשינוי',
        [System.Windows.Forms.MessageBoxButtons]::OK,
        [System.Windows.Forms.MessageBoxIcon]::Error
    )
}

function Apply-StaticIPv4 {
    $interfaceIndex = Get-SelectedInterfaceIndex
    if ($null -eq $interfaceIndex) {
        $statusLabel.Text = 'בחרו תחילה ממשק רשת.'
        return
    }

    $address = $ipAddressBox.Text.Trim()
    $mask = $subnetMaskBox.Text.Trim()
    $gateway = $gatewayBox.Text.Trim()

    if (-not (Test-IPv4Address -Address $address)) {
        [void][System.Windows.Forms.MessageBox]::Show('יש להזין כתובת IPv4 תקינה.', 'כתובת לא תקינה')
        return
    }

    try {
        $prefixLength = ConvertTo-PrefixLength -SubnetMask $mask
        if ($gateway -and -not (Test-IPv4Address -Address $gateway)) {
            throw 'יש להזין שער ברירת מחדל IPv4 תקין או להשאיר את השדה ריק.'
        }
        $null = Get-ValidatedDnsServers
    } catch {
        [void][System.Windows.Forms.MessageBox]::Show($_.Exception.Message, 'הגדרות IPv4 לא תקינות')
        return
    }

    if (-not (Test-Administrator)) {
        return
    }

    if (-not (Confirm-NetworkChange -Message 'להחליף את כתובת ה-IPv4 ואת שער ברירת המחדל של הממשק בערכים שמופיעים כאן? ייתכן שהחיבור הנוכחי ינותק.')) {
        return
    }

    try {
        Set-NetIPInterface -InterfaceIndex $interfaceIndex -AddressFamily IPv4 -Dhcp Disabled -ErrorAction Stop
        Get-NetIPAddress -InterfaceIndex $interfaceIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue |
            Where-Object { $_.PrefixOrigin -in @('Manual', 'Dhcp') } |
            Remove-NetIPAddress -Confirm:$false -ErrorAction Stop
        Get-NetRoute -InterfaceIndex $interfaceIndex -AddressFamily IPv4 -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue |
            Remove-NetRoute -Confirm:$false -ErrorAction Stop

        $newAddressParameters = @{
            InterfaceIndex = $interfaceIndex
            IPAddress = $address
            PrefixLength = $prefixLength
            ErrorAction = 'Stop'
        }
        if ($gateway) {
            $newAddressParameters.DefaultGateway = $gateway
        }
        New-NetIPAddress @newAddressParameters | Out-Null

        Set-DnsServers -InterfaceIndex $interfaceIndex
        $statusLabel.Text = 'הגדרות IPv4 סטטיות הוחלו.'
        Update-NetworkList
    } catch {
        Show-ChangeError -Operation 'החלת הגדרות IPv4 סטטיות' -ErrorMessage $_.Exception.Message
        Update-NetworkList
    }
}

function Set-DnsServers {
    param([Parameter(Mandatory = $true)][int]$InterfaceIndex)

    $servers = @(Get-ValidatedDnsServers)
    if ($servers.Count -gt 0) {
        Set-DnsClientServerAddress -InterfaceIndex $InterfaceIndex -ServerAddresses $servers -ErrorAction Stop
    } else {
        Set-DnsClientServerAddress -InterfaceIndex $InterfaceIndex -ResetServerAddresses -ErrorAction Stop
    }
}

function Get-ValidatedDnsServers {
    $servers = @($dnsServersBox.Text -split '[,;\s]+' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    foreach ($server in $servers) {
        if (-not (Test-IPv4Address -Address $server)) {
            throw "יש להזין כתובות IPv4 תקינות של שרתי DNS כשהן מופרדות בפסיקים, או להשאיר את השדה ריק. ערך לא תקין: $server"
        }
    }

    return $servers
}

function Apply-DnsServers {
    $interfaceIndex = Get-SelectedInterfaceIndex
    if ($null -eq $interfaceIndex) {
        $statusLabel.Text = 'בחרו תחילה ממשק רשת.'
        return
    }

    try {
        $null = Get-ValidatedDnsServers
    } catch {
        [void][System.Windows.Forms.MessageBox]::Show($_.Exception.Message, 'הגדרות DNS לא תקינות')
        return
    }

    if (-not (Test-Administrator)) {
        return
    }

    if (-not (Confirm-NetworkChange -Message 'להחיל את הגדרות שרתי ה-DNS שמופיעות כאן על הממשק הנבחר?')) {
        return
    }

    try {
        Set-DnsServers -InterfaceIndex $interfaceIndex
        $statusLabel.Text = 'הגדרות DNS הוחלו.'
        Update-NetworkList
    } catch {
        Show-ChangeError -Operation 'החלת הגדרות DNS' -ErrorMessage $_.Exception.Message
    }
}

function Enable-Dhcp {
    $interfaceIndex = Get-SelectedInterfaceIndex
    if ($null -eq $interfaceIndex) {
        $statusLabel.Text = 'בחרו תחילה ממשק רשת.'
        return
    }

    if (-not (Test-Administrator)) {
        return
    }

    if (-not (Confirm-NetworkChange -Message 'להפעיל DHCP עבור IPv4 ולאפס את שרתי ה-DNS בממשק הנבחר? ייתכן שהחיבור הנוכחי ינותק.')) {
        return
    }

    try {
        Set-NetIPInterface -InterfaceIndex $interfaceIndex -AddressFamily IPv4 -Dhcp Enabled -ErrorAction Stop
        Get-NetIPAddress -InterfaceIndex $interfaceIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue |
            Where-Object { $_.PrefixOrigin -eq 'Manual' } |
            Remove-NetIPAddress -Confirm:$false -ErrorAction Stop
        Get-NetRoute -InterfaceIndex $interfaceIndex -AddressFamily IPv4 -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue |
            Where-Object { $_.Protocol -eq 'NetMgmt' } |
            Remove-NetRoute -Confirm:$false -ErrorAction Stop
        Set-DnsClientServerAddress -InterfaceIndex $interfaceIndex -ResetServerAddresses -ErrorAction Stop

        $statusLabel.Text = 'DHCP הופעל והגדרות DNS אופסו לאוטומטיות.'
        Update-NetworkList
    } catch {
        Show-ChangeError -Operation 'הפעלת DHCP' -ErrorMessage $_.Exception.Message
        Update-NetworkList
    }
}

$form = New-Object System.Windows.Forms.Form
$form.Text = 'כלי רשת - NetworkTools'
$form.StartPosition = 'CenterScreen'
$form.ClientSize = New-Object System.Drawing.Size(1080, 490)
$form.MinimumSize = New-Object System.Drawing.Size(900, 470)
$form.RightToLeft = [System.Windows.Forms.RightToLeft]::Yes
$form.RightToLeftLayout = $true

$networkGrid = New-Object System.Windows.Forms.DataGridView
$networkGrid.Location = New-Object System.Drawing.Point(10, 10)
$networkGrid.Size = New-Object System.Drawing.Size(1060, 250)
$networkGrid.Anchor = 'Top, Left, Right'
$networkGrid.ReadOnly = $true
$networkGrid.AllowUserToAddRows = $false
$networkGrid.AllowUserToDeleteRows = $false
$networkGrid.AllowUserToResizeRows = $false
$networkGrid.MultiSelect = $false
$networkGrid.SelectionMode = 'FullRowSelect'
$networkGrid.RowHeadersVisible = $false
$networkGrid.AutoSizeColumnsMode = 'Fill'
$networkGrid.RightToLeft = [System.Windows.Forms.RightToLeft]::Yes
$networkGrid.Columns.Add('Adapter', 'ממשק רשת') | Out-Null
$networkGrid.Columns.Add('State', 'מצב') | Out-Null
$networkGrid.Columns.Add('IPAddress', 'כתובת IPv4') | Out-Null
$networkGrid.Columns.Add('SubnetMask', 'מסכת רשת') | Out-Null
$gatewayColumn = New-Object System.Windows.Forms.DataGridViewLinkColumn
$gatewayColumn.Name = 'Gateway'
$gatewayColumn.HeaderText = 'שער ברירת מחדל (לחצו לפתיחה)'
$gatewayColumn.TrackVisitedState = $false
$networkGrid.Columns.Add($gatewayColumn) | Out-Null
$networkGrid.Columns.Add('DNS', 'שרתי DNS') | Out-Null
$networkGrid.Columns.Add('AddressMode', 'הקצאת כתובת') | Out-Null
$networkGrid.Columns.Add('Internet', 'אינטרנט') | Out-Null
$networkGrid.Columns['Adapter'].FillWeight = 120
$networkGrid.Columns['State'].FillWeight = 55
$networkGrid.Columns['IPAddress'].FillWeight = 85
$networkGrid.Columns['SubnetMask'].FillWeight = 85
$networkGrid.Columns['Gateway'].FillWeight = 100
$networkGrid.Columns['DNS'].FillWeight = 145
$networkGrid.Columns['AddressMode'].FillWeight = 75
$networkGrid.Columns['Internet'].FillWeight = 60
$form.Controls.Add($networkGrid)

$settingsGroup = New-Object System.Windows.Forms.GroupBox
$settingsGroup.Text = 'שינוי הגדרות הממשק הנבחר'
$settingsGroup.Location = New-Object System.Drawing.Point(10, 270)
$settingsGroup.Size = New-Object System.Drawing.Size(1060, 155)
$settingsGroup.Anchor = 'Top, Left, Right'
$form.Controls.Add($settingsGroup)

function Add-EditorLabel {
    param([string]$Text, [int]$X, [int]$Y, [int]$Width = 100)

    $label = New-Object System.Windows.Forms.Label
    $label.Text = $Text
    $label.Location = New-Object System.Drawing.Point($X, $Y)
    $label.Size = New-Object System.Drawing.Size($Width, 22)
    $label.TextAlign = 'MiddleRight'
    $settingsGroup.Controls.Add($label)
}

function Add-EditorTextBox {
    param([int]$X, [int]$Y, [int]$Width)

    $textBox = New-Object System.Windows.Forms.TextBox
    $textBox.Location = New-Object System.Drawing.Point($X, $Y)
    $textBox.Size = New-Object System.Drawing.Size($Width, 22)
    $settingsGroup.Controls.Add($textBox)
    return $textBox
}

Add-EditorLabel -Text 'כתובת IPv4' -X 12 -Y 28 -Width 95
$ipAddressBox = Add-EditorTextBox -X 110 -Y 28 -Width 190
Add-EditorLabel -Text 'מסכת רשת' -X 315 -Y 28 -Width 95
$subnetMaskBox = Add-EditorTextBox -X 410 -Y 28 -Width 190
Add-EditorLabel -Text 'שער ברירת מחדל' -X 615 -Y 28 -Width 105
$gatewayBox = Add-EditorTextBox -X 720 -Y 28 -Width 300

Add-EditorLabel -Text 'שרתי DNS' -X 12 -Y 62 -Width 95
$dnsServersBox = Add-EditorTextBox -X 110 -Y 62 -Width 490
$dnsHintLabel = New-Object System.Windows.Forms.Label
$dnsHintLabel.Text = 'הפרידו בין כתובות IPv4 בפסיקים; שדה ריק מאפס DNS לאוטומטי.'
$dnsHintLabel.Location = New-Object System.Drawing.Point(610, 62)
$dnsHintLabel.Size = New-Object System.Drawing.Size(420, 22)
$dnsHintLabel.TextAlign = 'MiddleRight'
$settingsGroup.Controls.Add($dnsHintLabel)

$staticButton = New-Object System.Windows.Forms.Button
$staticButton.Text = 'החלת IPv4 סטטי'
$staticButton.Location = New-Object System.Drawing.Point(12, 105)
$staticButton.Size = New-Object System.Drawing.Size(140, 30)
$settingsGroup.Controls.Add($staticButton)

$dhcpButton = New-Object System.Windows.Forms.Button
$dhcpButton.Text = 'הפעלת DHCP'
$dhcpButton.Location = New-Object System.Drawing.Point(162, 105)
$dhcpButton.Size = New-Object System.Drawing.Size(130, 30)
$settingsGroup.Controls.Add($dhcpButton)

$dnsButton = New-Object System.Windows.Forms.Button
$dnsButton.Text = 'החלת DNS בלבד'
$dnsButton.Location = New-Object System.Drawing.Point(302, 105)
$dnsButton.Size = New-Object System.Drawing.Size(130, 30)
$settingsGroup.Controls.Add($dnsButton)

$refreshButton = New-Object System.Windows.Forms.Button
$refreshButton.Text = 'רענון'
$refreshButton.Location = New-Object System.Drawing.Point(442, 105)
$refreshButton.Size = New-Object System.Drawing.Size(100, 30)
$settingsGroup.Controls.Add($refreshButton)

$statusLabel = New-Object System.Windows.Forms.Label
$statusLabel.Text = 'שינויים דורשים הרשאות מנהל מערכת.'
$statusLabel.Location = New-Object System.Drawing.Point(10, 438)
$statusLabel.Size = New-Object System.Drawing.Size(1060, 25)
$statusLabel.Anchor = 'Top, Left, Right'
$form.Controls.Add($statusLabel)

$networkGrid.Add_SelectionChanged({ Set-EditorFromSelection })
$networkGrid.Add_CellContentClick({
    param($sender, $eventArgs)

    if ($eventArgs.RowIndex -lt 0 -or $eventArgs.ColumnIndex -ne $networkGrid.Columns['Gateway'].Index) {
        return
    }

    $gateway = [string]$networkGrid.Rows[$eventArgs.RowIndex].Cells['Gateway'].Value
    if (-not (Test-IPv4Address -Address $gateway)) {
        return
    }

    try {
        Start-Process -FilePath "http://$gateway" -ErrorAction Stop
    } catch {
        [void][System.Windows.Forms.MessageBox]::Show(
            "לא ניתן לפתוח את השער בדפדפן:`r`n$($_.Exception.Message)",
            'NetworkTools - שגיאת דפדפן',
            [System.Windows.Forms.MessageBoxButtons]::OK,
            [System.Windows.Forms.MessageBoxIcon]::Error
        )
    }
})
$staticButton.Add_Click({ Apply-StaticIPv4 })
$dhcpButton.Add_Click({ Enable-Dhcp })
$dnsButton.Add_Click({ Apply-DnsServers })
$refreshButton.Add_Click({ Update-NetworkList })
$form.Add_Shown({ Update-NetworkList })

[void]$form.ShowDialog()
