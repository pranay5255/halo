// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {SessionCapAccount} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract SessionCapAccountFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    uint8 private constant V = 27;
    bytes32 private constant R = bytes32(0x79BE667EF9DCBBAC55A06295CE870B07029BFCDB2DCE28D959F2815B16F81798);
    bytes32 private constant S = bytes32(0x79BE667EF9DCBBAC55A06295CE870B07029BFCDB2DCE28D959F2815B16F81798);

    event Funded(address indexed from, uint256 amount);
    event SessionRegistered(address indexed key, uint256 budget);
    event Executed(address indexed to, uint256 value, uint256 indexed nonce);

    SessionCapAccount private acct;
    address private entryPoint;

    function setUp() external {
        entryPoint = address(0xE47A);
        acct = new SessionCapAccount(address(this), entryPoint, 3 ether);
        vm.deal(address(this), 10 ether);
        acct.fund{value: 5 ether}();
    }

    function _digest(address a, address to, uint256 value, uint256 n) private pure returns (bytes32) {
        return keccak256(abi.encode(a, to, value, n));
    }

    function _keyFor(bytes32 d) private pure returns (address) {
        return ecrecover(d, V, R, S);
    }

    function _registerFor(address to, uint256 value, uint256 n, uint256 budget) private {
        acct.registerSession(_keyFor(_digest(address(acct), to, value, n)), budget);
    }

    function testFundAcceptsEthAndEmits() external {
        vm.expectEmit(true, false, false, true, address(acct));
        emit Funded(address(this), 1 ether);
        acct.fund{value: 1 ether}();
        require(address(acct).balance == 6 ether, "balance mismatch");
    }

    function testOwnerRegistersSession() external {
        address key = address(0x5E55);
        vm.expectEmit(true, false, false, true, address(acct));
        emit SessionRegistered(key, 4 ether);
        acct.registerSession(key, 4 ether);
        require(acct.sessionKey() == key, "key mismatch");
        require(acct.sessionBudget() == 4 ether, "budget mismatch");
    }

    function testEntryPointExecutionPaysOutAndEmits() external {
        address payee = address(0x9A1);
        _registerFor(payee, 1 ether, 0, 2 ether);
        vm.expectEmit(true, true, false, true, address(acct));
        emit Executed(payee, 1 ether, 0);
        vm.prank(entryPoint);
        acct.execute(payable(payee), 1 ether, 0, V, R, S);
        require(payee.balance == 1 ether, "payee not paid");
        require(acct.nonce() == 1, "nonce not advanced");
        require(acct.sessionBudget() == 1 ether, "budget not reduced");
        require(acct.accountSpent() == 1 ether, "spent not recorded");
    }

    function testSequentialExecutionsAdvanceNonce() external {
        address payee = address(0x9B2);
        _registerFor(payee, 0.75 ether, 0, 2 ether);
        vm.prank(entryPoint);
        acct.execute(payable(payee), 0.75 ether, 0, V, R, S);
        _registerFor(payee, 0.75 ether, 1, 2 ether);
        vm.prank(entryPoint);
        acct.execute(payable(payee), 0.75 ether, 1, V, R, S);
        require(acct.nonce() == 2, "nonce mismatch");
        require(acct.accountSpent() == 1.5 ether, "spent mismatch");
        require(payee.balance == 1.5 ether, "payee balance mismatch");
    }

    function testFundZeroReverts() external {
        try acct.fund{value: 0}() { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
    }

    function testStaleNonceReverts() external {
        address payee = address(0xBEE4);
        _registerFor(payee, 1 ether, 7, 2 ether);
        vm.prank(entryPoint);
        try acct.execute(payable(payee), 1 ether, 7, V, R, S) { revert("expected InvalidNonce"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidNonce.selector)));
        }
        require(acct.nonce() == 0, "nonce changed");
    }

    function testSessionBudgetExceededReverts() external {
        address payee = address(0xBEE5);
        _registerFor(payee, 2 ether + 1, 0, 2 ether);
        vm.prank(entryPoint);
        try acct.execute(payable(payee), 2 ether + 1, 0, V, R, S) { revert("expected SessionBudgetExceeded"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.SessionBudgetExceeded.selector)));
        }
        require(acct.accountSpent() == 0, "spent changed");
    }

    function testAccountCapExceededReverts() external {
        address payee = address(0xBEE6);
        _registerFor(payee, 3 ether + 1, 0, 5 ether);
        vm.prank(entryPoint);
        try acct.execute(payable(payee), 3 ether + 1, 0, V, R, S) { revert("expected AccountCapExceeded"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.AccountCapExceeded.selector)));
        }
        require(acct.accountSpent() == 0, "spent changed");
    }

    function testInvalidSignerReverts() external {
        address payee = address(0xBEE7);
        _registerFor(payee, 1 ether, 0, 2 ether);
        bytes32 s2 = bytes32(uint256(S) + 1);
        vm.prank(entryPoint);
        try acct.execute(payable(payee), 1 ether, 0, V, R, s2) { revert("expected InvalidSigner"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidSigner.selector)));
        }
        require(acct.accountSpent() == 0, "spent changed");
    }

    function testRegisterSessionNotOwnerReverts() external {
        acct.registerSession(address(0x5E55), 1 ether);
        address rogue = address(0x06E6);
        vm.prank(rogue);
        try acct.registerSession(rogue, 1 ether) { revert("expected NotOwner"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotOwner.selector)));
        }
        require(acct.sessionKey() == address(0x5E55), "session key changed");
    }
}
