// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {CypressTierMultisig} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
}

contract PropertyReceiver {
    uint256 public received;

    receive() external payable {
        received += msg.value;
    }
}

contract CypressTierMultisigPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function _deploy() private returns (CypressTierMultisig wallet, address signer1, address signer2, address signer3, address collector) {
        signer1 = address(0xA11CE1);
        signer2 = address(0xB22CE2);
        signer3 = address(0xC33CE3);
        collector = address(0xFEE123);
        address[] memory signers = new address[](3);
        signers[0] = signer1;
        signers[1] = signer2;
        signers[2] = signer3;
        wallet = new CypressTierMultisig(signers, 2, collector, 5 ether, 10 ether, 500, 200, 100);
    }

    function testUnprivilegedCallerCannotReplaceFeeCollector() external {
        (CypressTierMultisig wallet, , , , address originalCollector) = _deploy();
        address rogue = address(0xBAD55);

        vm.prank(rogue);
        try wallet.setFeeCollector(rogue) {
            revert("expected NotAdmin");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotAdmin.selector)), "wrong error");
        }

        require(wallet.feeCollector() == originalCollector, "collector changed by non admin");
    }

    function testUnauthorizedCollectorChangeCannotRedirectExecutionFees() external {
        (CypressTierMultisig wallet, address signer1, address signer2, address signer3, address originalCollector) = _deploy();
        PropertyReceiver receiver = new PropertyReceiver();
        address rogue = address(0xBAD66);

        vm.deal(address(this), 3 ether);
        wallet.deposit{value: 3 ether}();

        vm.prank(rogue);
        try wallet.setFeeCollector(rogue) {
            revert("expected NotAdmin");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotAdmin.selector)), "wrong error");
        }

        vm.prank(signer1);
        wallet.submitTransaction(address(receiver), 2 ether, "");
        vm.prank(signer1);
        wallet.approveTransaction(0);
        vm.prank(signer2);
        wallet.approveTransaction(0);
        vm.prank(signer3);
        wallet.executeTransaction(0);

        uint256 expectedFee = (2 ether * 500) / 10_000;
        require(originalCollector.balance == expectedFee, "original collector did not receive fee");
        require(rogue.balance == 0, "rogue redirected fee");
        require(wallet.feeCollector() == originalCollector, "collector changed");
    }
}
