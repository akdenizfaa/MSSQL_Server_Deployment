#!/usr/bin/python
from ansible.module_utils.basic import AnsibleModule
m = AnsibleModule(argument_spec=dict(reboot_timeout=dict(type='int'), msg=dict()), supports_check_mode=True)
m.exit_json(changed=True, rebooted=True, elapsed=1)
