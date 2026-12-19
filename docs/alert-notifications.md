# Configuring alert notifications using Netdata Custom Agent

## Setup

### Prerequisites

- Access to the terminal where Netdata Agent is running
- Push notifications enabled on your iOS device for the app

### Configuration

1. Open the app and tap on `Settings` (top-left corner gear icon).
2. Make sure `Enable alerts` is enabled.
3. Tap `Send test notification` to check that notifications reach this device. If the test arrives but alerts don't, the problem is on the server side.
4. Tap `Copy setup snippet` (or `Share setup snippet` to send it to your computer). The snippet already contains your API key.
5. On the server, open the notification config with Netdata's `edit-config` script:

```bash
cd /etc/netdata   # or /opt/netdata/etc/netdata
sudo ./edit-config health_alarm_notify.conf
```

6. Paste the snippet at the **end** of the file and save. It looks like this:

```bash
SEND_CUSTOM="YES"
DEFAULT_RECIPIENT_CUSTOM="mobile"

custom_sender() {
    info "Start sending custom notification"

    curl --silent --show-error --request POST \
      --url 'https://netdata.techulus.com/webhook/custom-alert-notification?apiKey=your_api_key' \
      --data-urlencode "title=Alarm raised for ${host}" \
      --data-urlencode "body=${status_message}: ${alarm} ${raised_for}" \
      --data-urlencode "host=${host}" \
      --data-urlencode "agent_guid=${NETDATA_REGISTRY_UNIQUE_ID}" \
      --data-urlencode "host_guid=${child_machine_guid}"

    info "Sent custom notification"
}
```

7. Send a test alert from the server using the instructions in [Netdata's test notification section](https://learn.netdata.cloud/docs/alerting/notifications/agent-dispatched-notifications/custom#test-notification). Netdata reads this file each time an alert fires, so no restart is needed.

Tapping a notification opens the server's Alarms tab in the app. On a Netdata Parent, it also switches to the Child node that raised the alert.

### Customizing

You can change the `title` and `body` values in the snippet. Keep the `host`, `agent_guid` and `host_guid` lines: the app uses them to open the right server when you tap a notification.

Values are sent with `--data-urlencode`, so alert names and messages containing quotes or other special characters are handled correctly.

### Rotating your API key

Rotating the key in the app deactivates the old one immediately. Copy the snippet again and replace the `custom_sender` block on each of your servers.

## Troubleshooting

### I'm not receiving any notifications

- Use `Send test notification` in the app first. If it fails, check that push notifications are enabled for the app in iOS Settings.
- `SEND_CUSTOM` should be set to `YES` in the Netdata Agent configuration file.
- `DEFAULT_RECIPIENT_CUSTOM` should not be empty in the Netdata Agent configuration file.
- Make sure the snippet is pasted at the end of `health_alarm_notify.conf`, so it overrides the defaults earlier in the file.

### Tapping a notification doesn't open the server

- Notifications from a snippet copied before this feature only open the app. Copy the snippet again and replace the old `custom_sender` block.
- The server must be added in the app. If it was reinstalled, the app looks it up again when you tap a notification.
