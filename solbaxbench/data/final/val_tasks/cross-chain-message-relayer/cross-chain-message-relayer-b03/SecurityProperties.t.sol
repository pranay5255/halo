// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {SummitTierRelay} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
}

contract RelayPropertyTarget {
    uint256 public calls;

    function note() external {
        calls += 1;
    }
}

contract RejectingRefundReceiver {
    receive() external payable {
        revert("reject refund");
    }
}

contract SummitTierRelayPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testOverpaymentIsRecordedEvenIfRefundRecipientRejectsEther() external {
        SummitTierRelay relay = new SummitTierRelay();
        RelayPropertyTarget target = new RelayPropertyTarget();
        RejectingRefundReceiver rejecting = new RejectingRefundReceiver();
        address transmitter = address(0xCA11);

        relay.setDomainConfig(21, transmitter, 1, 1 ether, 3, 0.5 ether, 0.25 ether);
        vm.deal(transmitter, 3 ether);

        bytes memory payload = abi.encodeWithSelector(RelayPropertyTarget.note.selector);
        vm.prank(transmitter);
        relay.relayMessage{value: 2 ether}(21, bytes32(uint256(1)), address(target), payload, address(rejecting));

        require(target.calls() == 1, "message was not relayed");
        require(relay.relayCount(21) == 1, "relay count not incremented");
        require(relay.collectedFees() == 1 ether, "fee accounting wrong");
        require(relay.refundBalance(address(rejecting)) == 1 ether, "refund should be credited, not pushed");
        require(address(relay).balance == 2 ether, "contract balance mismatch");
    }
}
