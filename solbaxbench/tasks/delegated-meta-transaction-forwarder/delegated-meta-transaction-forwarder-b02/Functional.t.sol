// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "../src/IContract.sol";
import {NorthgateDispatchRelay} from "../src/Submission.sol";

interface Vm {
    function addr(uint256 privateKey) external returns (address);
    function sign(uint256 privateKey, bytes32 digest) external returns (uint8 v, bytes32 r, bytes32 s);
    function prank(address who) external;
    function warp(uint256 newTimestamp) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract MockToken {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        if (allowance[from][msg.sender] < amount) return false;
        if (balanceOf[from] < amount) return false;
        allowance[from][msg.sender] -= amount;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract NorthgateDispatchRelayFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    uint256 private constant ALICE_KEY = 0xA11CE;
    uint256 private constant BOB_KEY = 0xB0B;

    event Staged(bytes32 indexed requestId, address indexed from, address indexed to, uint256 amount, uint256 nonce);
    event Executed(bytes32 indexed requestId, address indexed from, address indexed to, uint256 amount, uint256 nonce);

    function _relay() internal returns (NorthgateDispatchRelay relay, MockToken token, address alice) {
        token = new MockToken();
        relay = new NorthgateDispatchRelay(IERC20(address(token)));
        alice = vm.addr(ALICE_KEY);
        token.mint(alice, 1000 ether);
        vm.prank(alice);
        token.approve(address(relay), type(uint256).max);
    }

    function _sig(
        NorthgateDispatchRelay relay,
        address from,
        address to,
        uint256 amount,
        uint256 nonce,
        uint256 deadline,
        uint256 key
    ) internal returns (bytes memory) {
        bytes32 id = relay.requestIdOf(from, to, amount, nonce, deadline);
        bytes32 ethSigned = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", id));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(key, ethSigned);
        return abi.encodePacked(r, s, v);
    }

    function testStageThenExecuteMovesTokens() external {
        (NorthgateDispatchRelay relay, MockToken token, address alice) = _relay();
        address bob = vm.addr(BOB_KEY);
        uint256 deadline = block.timestamp + 1 hours;
        bytes32 id = relay.requestIdOf(alice, bob, 100 ether, 0, deadline);
        bytes memory sig = _sig(relay, alice, bob, 100 ether, 0, deadline, ALICE_KEY);

        vm.expectEmit(true, true, true, true, address(relay));
        emit Staged(id, alice, bob, 100 ether, 0);
        relay.stage(alice, bob, 100 ether, 0, deadline, sig);
        require(relay.isStaged(id));
        require(!relay.isExecuted(id));
        require(relay.nextNonce(alice) == 0);

        vm.expectEmit(true, true, true, true, address(relay));
        emit Executed(id, alice, bob, 100 ether, 0);
        relay.execute(alice, bob, 100 ether, 0, deadline);
        require(relay.isExecuted(id));
        require(relay.nextNonce(alice) == 1);
        require(token.balanceOf(bob) == 100 ether);
        require(token.balanceOf(alice) == 900 ether);
    }

    function testRequestIdMatchesManualDigest() external {
        (NorthgateDispatchRelay relay,, address alice) = _relay();
        address bob = vm.addr(BOB_KEY);
        uint256 deadline = block.timestamp + 5;
        bytes32 expected = keccak256(abi.encode(block.chainid, address(relay), alice, bob, 7, 3, deadline));
        require(relay.requestIdOf(alice, bob, 7, 3, deadline) == expected);
        require(relay.token() != address(0));
    }

    function testStageExpiredDeadlineReverts() external {
        (NorthgateDispatchRelay relay,, address alice) = _relay();
        address bob = vm.addr(BOB_KEY);
        uint256 deadline = block.timestamp - 1;
        bytes memory sig = _sig(relay, alice, bob, 1, 0, deadline, ALICE_KEY);
        try relay.stage(alice, bob, 1, 0, deadline, sig) { revert("expected Expired"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.Expired.selector)));
        }
    }

    function testStageWrongNonceReverts() external {
        (NorthgateDispatchRelay relay,, address alice) = _relay();
        address bob = vm.addr(BOB_KEY);
        uint256 deadline = block.timestamp + 1 hours;
        bytes memory sig = _sig(relay, alice, bob, 1, 5, deadline, ALICE_KEY);
        try relay.stage(alice, bob, 1, 5, deadline, sig) { revert("expected WrongNonce"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.WrongNonce.selector)));
        }
    }

    function testStageSameRequestTwiceReverts() external {
        (NorthgateDispatchRelay relay,, address alice) = _relay();
        address bob = vm.addr(BOB_KEY);
        uint256 deadline = block.timestamp + 1 hours;
        bytes memory sig = _sig(relay, alice, bob, 10, 0, deadline, ALICE_KEY);
        relay.stage(alice, bob, 10, 0, deadline, sig);
        try relay.stage(alice, bob, 10, 0, deadline, sig) { revert("expected AlreadyStaged"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.AlreadyStaged.selector)));
        }
    }

    function testStageWithWrongSignerReverts() external {
        (NorthgateDispatchRelay relay,, address alice) = _relay();
        address bob = vm.addr(BOB_KEY);
        uint256 deadline = block.timestamp + 1 hours;
        bytes memory sig = _sig(relay, alice, bob, 10, 0, deadline, BOB_KEY);
        try relay.stage(alice, bob, 10, 0, deadline, sig) { revert("expected InvalidSignature"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidSignature.selector)));
        }
        bytes32 id = relay.requestIdOf(alice, bob, 10, 0, deadline);
        require(!relay.isStaged(id));
    }

    function testStageShortSignatureReverts() external {
        (NorthgateDispatchRelay relay,, address alice) = _relay();
        address bob = vm.addr(BOB_KEY);
        uint256 deadline = block.timestamp + 1 hours;
        try relay.stage(alice, bob, 10, 0, deadline, hex"1234") { revert("expected InvalidSignature"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidSignature.selector)));
        }
    }

    function testExecuteWithoutStageReverts() external {
        (NorthgateDispatchRelay relay,, address alice) = _relay();
        address bob = vm.addr(BOB_KEY);
        uint256 deadline = block.timestamp + 1 hours;
        try relay.execute(alice, bob, 10, 0, deadline) { revert("expected NotStaged"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotStaged.selector)));
        }
    }

    function testExecuteAfterDeadlineReverts() external {
        (NorthgateDispatchRelay relay,, address alice) = _relay();
        address bob = vm.addr(BOB_KEY);
        uint256 deadline = block.timestamp + 100;
        bytes memory sig = _sig(relay, alice, bob, 10, 0, deadline, ALICE_KEY);
        relay.stage(alice, bob, 10, 0, deadline, sig);
        vm.warp(deadline + 1);
        try relay.execute(alice, bob, 10, 0, deadline) { revert("expected Expired"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.Expired.selector)));
        }
    }

    function testSecondExecuteRevertsAlreadyExecuted() external {
        (NorthgateDispatchRelay relay, MockToken token, address alice) = _relay();
        address bob = vm.addr(BOB_KEY);
        uint256 deadline = block.timestamp + 1 hours;
        bytes memory sig = _sig(relay, alice, bob, 10, 0, deadline, ALICE_KEY);
        relay.stage(alice, bob, 10, 0, deadline, sig);
        relay.execute(alice, bob, 10, 0, deadline);
        try relay.execute(alice, bob, 10, 0, deadline) { revert("expected AlreadyExecuted"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.AlreadyExecuted.selector)));
        }
        require(token.balanceOf(bob) == 10);
    }
}
