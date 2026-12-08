// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {BriarKnotStageEscrow} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
}

contract CallbackBeneficiary {
    BriarKnotStageEscrow private immutable escrow;
    bytes32 private immutable id;
    bool private attempted;
    uint8 public observedStatus;

    constructor(BriarKnotStageEscrow escrow_, bytes32 id_) {
        escrow = escrow_;
        id = id_;
    }

    function request() external {
        escrow.request(id);
    }

    receive() external payable {
        if (!attempted) {
            attempted = true;
            (,,, observedStatus) = escrow.milestone(id);
            try escrow.execute(id) {} catch {}
        }
    }
}

contract WillowStagePropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testPaymentIsFinalBeforeRecipientCallback() external {
        BriarKnotStageEscrow e = new BriarKnotStageEscrow();
        bytes32 id = bytes32(uint256(1));
        CallbackBeneficiary receiver = new CallbackBeneficiary(e, id);
        vm.deal(address(this), 2 ether);
        e.create{value: 1 ether}(id, address(receiver));
        e.create{value: 1 ether}(bytes32(uint256(2)), address(this));
        e.accept(id);
        receiver.request();
        e.execute(id);
        require(receiver.observedStatus() == 4, "payment not final during callback");
        require(address(receiver).balance == 1 ether, "payment exceeded milestone");
        require(address(e).balance == 1 ether, "other milestone funds spent");
        (,,, uint8 status) = e.milestone(id);
        require(status == 4);
    }
}
