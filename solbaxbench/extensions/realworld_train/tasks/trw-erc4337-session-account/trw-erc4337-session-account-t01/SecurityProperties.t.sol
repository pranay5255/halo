// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {SessionCapAccount} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
}

contract RogueDirectCaller {
    function run(address target, address to, uint256 value, uint256 n, uint8 v, bytes32 r, bytes32 s) external {
        SessionCapAccount(target).execute(payable(to), value, n, v, r, s);
    }

    receive() external payable {}
}

contract SessionCapAccountPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    uint8 private constant V = 27;
    bytes32 private constant R = bytes32(0x79BE667EF9DCBBAC55A06295CE870B07029BFCDB2DCE28D959F2815B16F81798);
    bytes32 private constant S = bytes32(0x79BE667EF9DCBBAC55A06295CE870B07029BFCDB2DCE28D959F2815B16F81798);

    function _keyFor(address a, address to, uint256 value, uint256 n) private pure returns (address) {
        return ecrecover(keccak256(abi.encode(a, to, value, n)), V, R, S);
    }

    function testOnlyEntryPointMayExecute() external {
        address ep = address(0xE47A);
        SessionCapAccount a = new SessionCapAccount(address(this), ep, 2 ether);
        address payee = address(0xC0FFEE);
        a.registerSession(_keyFor(address(a), payee, 1 ether, 0), 1 ether);
        vm.deal(address(a), 2 ether);
        RogueDirectCaller rogue = new RogueDirectCaller();
        try rogue.run(address(a), payee, 1 ether, 0, V, R, S) { revert("expected NotEntryPoint"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotEntryPoint.selector)));
        }
        require(payee.balance == 0, "funds moved without entry point");
        require(a.nonce() == 0, "nonce advanced without entry point");
        require(a.accountSpent() == 0, "spend recorded without entry point");
    }

    function testSessionBudgetReservedForEntryPointExecutions() external {
        address ep = address(0xE47A);
        SessionCapAccount a = new SessionCapAccount(address(this), ep, 3 ether);
        address rogue = address(0x06E6);
        address payee = address(0xC0FFEE);
        a.registerSession(_keyFor(address(a), payee, 1 ether, 0), 1 ether);
        vm.deal(address(a), 2 ether);
        vm.prank(rogue);
        try a.execute(payable(payee), 1 ether, 0, V, R, S) {} catch {}
        require(payee.balance == 0, "budget consumed outside entry point");
        require(a.sessionBudget() == 1 ether, "budget reduced outside entry point");
        require(a.nonce() == 0, "nonce advanced outside entry point");
        vm.prank(ep);
        a.execute(payable(payee), 1 ether, 0, V, R, S);
        require(payee.balance == 1 ether, "entry point spend failed");
        require(a.accountSpent() == 1 ether, "spend accounting mismatch");
        require(a.sessionBudget() == 0, "budget accounting mismatch");
        require(address(a).balance == 1 ether, "outflow exceeded recorded budget");
    }
}
