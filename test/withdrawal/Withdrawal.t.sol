// SPDX-License-Identifier: MIT
// Damn Vulnerable DeFi v4 (https://damnvulnerabledefi.xyz)
pragma solidity =0.8.25;

import {Test, console} from "forge-std/Test.sol";
import {L1Gateway} from "../../src/withdrawal/L1Gateway.sol";
import {L1Forwarder} from "../../src/withdrawal/L1Forwarder.sol";
import {L2MessageStore} from "../../src/withdrawal/L2MessageStore.sol";
import {L2Handler} from "../../src/withdrawal/L2Handler.sol";
import {TokenBridge} from "../../src/withdrawal/TokenBridge.sol";
import {DamnValuableToken} from "../../src/DamnValuableToken.sol";

contract WithdrawalChallenge is Test {
    address deployer = makeAddr("deployer");
    address player = makeAddr("player");

    // Mock addresses of the bridge's L2 components
    address l2MessageStore = makeAddr("l2MessageStore");
    address l2TokenBridge = makeAddr("l2TokenBridge");
    address l2Handler = makeAddr("l2Handler");

    uint256 constant START_TIMESTAMP = 1718786915;
    uint256 constant INITIAL_BRIDGE_TOKEN_AMOUNT = 1_000_000e18;
    uint256 constant WITHDRAWALS_AMOUNT = 4;
    bytes32 constant WITHDRAWALS_ROOT = 0x4e0f53ae5c8d5bc5fd1a522b9f37edfd782d6f4c7d8e0df1391534c081233d9e;

    TokenBridge l1TokenBridge;
    DamnValuableToken token;
    L1Forwarder l1Forwarder;
    L1Gateway l1Gateway;

    struct MessageData {
        bytes32 id;
        uint256 nonce;
        address caller;
        address target;
        uint256 timestamp;
        bytes data; 
    }

    struct Log {
        bytes32[] topics;
        bytes data;}

    modifier checkSolvedByPlayer() {
        vm.startPrank(player, player);
        _;
        vm.stopPrank();
        _isSolved();
    }

    /**
     * SETS UP CHALLENGE - DO NOT TOUCH
     */
    function setUp() public {
        startHoax(deployer);

        // Start at some realistic timestamp
        vm.warp(START_TIMESTAMP);

        // Deploy token
        token = new DamnValuableToken();

        // Deploy and setup infra for message passing
        l1Gateway = new L1Gateway();
        l1Forwarder = new L1Forwarder(l1Gateway);
        l1Forwarder.setL2Handler(address(l2Handler));

        // Deploy token bridge on L1
        l1TokenBridge = new TokenBridge(token, l1Forwarder, l2TokenBridge);

        // Set bridge's token balance, manually updating the `totalDeposits` value (at slot 0)
        token.transfer(address(l1TokenBridge), INITIAL_BRIDGE_TOKEN_AMOUNT);
        vm.store(address(l1TokenBridge), 0, bytes32(INITIAL_BRIDGE_TOKEN_AMOUNT));

        // Set withdrawals root in L1 gateway
        l1Gateway.setRoot(WITHDRAWALS_ROOT);

        // Grant player the operator role
        l1Gateway.grantRoles(player, l1Gateway.OPERATOR_ROLE());

        vm.stopPrank();
    }

    /**
     * VALIDATES INITIAL CONDITIONS - DO NOT TOUCH
     */
    function test_assertInitialState() public view {
        assertEq(l1Forwarder.owner(), deployer);
        assertEq(address(l1Forwarder.gateway()), address(l1Gateway));

        assertEq(l1Gateway.owner(), deployer);
        assertEq(l1Gateway.rolesOf(player), l1Gateway.OPERATOR_ROLE());
        assertEq(l1Gateway.DELAY(), 7 days);
        assertEq(l1Gateway.root(), WITHDRAWALS_ROOT);

        assertEq(token.balanceOf(address(l1TokenBridge)), INITIAL_BRIDGE_TOKEN_AMOUNT);
        assertEq(l1TokenBridge.totalDeposits(), INITIAL_BRIDGE_TOKEN_AMOUNT);
    }

    /**
     * CODE YOUR SOLUTION HERE
     */
    function test_withdrawal() public checkSolvedByPlayer {
        console.log("test_withdrawal");
        MessageData[] memory messages = getInfoFromJson();
   
        revert();
        _isSolved();
        
    }

    function getInfoFromJson() internal view returns (MessageData[] memory) {

        string memory json = vm.readFile("test/withdrawal/withdrawals.json");
        // JSON Parsing / Deserialization
        bytes memory encodedLogs = vm.parseJson(json);
        Log[] memory rawLogs = abi.decode(encodedLogs, (Log[]));

        MessageData[] memory messages = new MessageData[](rawLogs.length);
        for(uint256 i = 0; i < rawLogs.length; i++) {
            (bytes32 id, uint256 timestamp, bytes memory message) = abi.decode(
            rawLogs[i].data, 
            (bytes32, uint256, bytes)
        );
            messages[i] = MessageData({
                id: id,
                nonce: uint256(rawLogs[i].topics[1]),
                caller: address(uint160(uint256(rawLogs[i].topics[2]))),
                target: address(uint160(uint256(rawLogs[i].topics[3]))),
                timestamp: timestamp,
                data: message
            });

           ///////////console.log///////////////
           bytes4 selector = bytes4(message);
           bytes memory payload = new bytes(message.length - 4);
            for (uint256 j = 0; j < payload.length; j++) {
                payload[j] = message[j + 4];
            }
            
            (address to, uint256 amount) = abi.decode(payload, (address, uint256));
            console.log("Index:", i);
            console.log("Log Target (L1):", messages[i].target);
            console.log("selector:", vm.toString(selector));
            console.log("Data 'to':    ", to);
            console.log("Data 'amount':", amount);
            
//              Index: 0
//   Log Target (L1): 0xfF2Bd636B9Fc89645C2D336aeaDE2E4AbaFe1eA5
//   selector: 0x01210a3800000000000000000000000000000000000000000000000000000000
//   Data 'to':     0x0000000000000000000000000000000000000000
//   Data 'amount': 288483288054367906220850725411644340988520946374
//   Index: 1
//   Log Target (L1): 0xfF2Bd636B9Fc89645C2D336aeaDE2E4AbaFe1eA5
//   selector: 0x01210a3800000000000000000000000000000000000000000000000000000000
//   Data 'to':     0x0000000000000000000000000000000000000001
//   Data 'amount': 168927009270134003651979802273137161033195330878
//   Index: 2
//   Log Target (L1): 0xfF2Bd636B9Fc89645C2D336aeaDE2E4AbaFe1eA5
//   selector: 0x01210a3800000000000000000000000000000000000000000000000000000000
//   Data 'to':     0x0000000000000000000000000000000000000002
//   Data 'amount': 1337495327648242980495242236824210641196093699296
//   Index: 3
//   Log Target (L1): 0xfF2Bd636B9Fc89645C2D336aeaDE2E4AbaFe1eA5
//   selector: 0x01210a3800000000000000000000000000000000000000000000000000000000
//   Data 'to':     0x0000000000000000000000000000000000000003
//   Data 'amount': 588676573234692998751077923129112623659059952987
        
        }
        return messages;

    }

    /**
     * CHECKS SUCCESS CONDITIONS - DO NOT TOUCH
     */
    function _isSolved() private view {
        // Token bridge still holds most tokens
        assertLt(token.balanceOf(address(l1TokenBridge)), INITIAL_BRIDGE_TOKEN_AMOUNT);
        assertGt(token.balanceOf(address(l1TokenBridge)), INITIAL_BRIDGE_TOKEN_AMOUNT * 99e18 / 100e18);

        // Player doesn't have tokens
        assertEq(token.balanceOf(player), 0);

        // All withdrawals in the given set (including the suspicious one) must have been marked as processed and finalized in the L1 gateway
        assertGe(l1Gateway.counter(), WITHDRAWALS_AMOUNT, "Not enough finalized withdrawals");
        assertTrue(
            l1Gateway.finalizedWithdrawals(hex"eaebef7f15fdaa66ecd4533eefea23a183ced29967ea67bc4219b0f1f8b0d3ba"),
            "First withdrawal not finalized"
        );
        assertTrue(
            l1Gateway.finalizedWithdrawals(hex"0b130175aeb6130c81839d7ad4f580cd18931caf177793cd3bab95b8cbb8de60"),
            "Second withdrawal not finalized"
        );
        assertTrue(
            l1Gateway.finalizedWithdrawals(hex"baee8dea6b24d327bc9fcd7ce867990427b9d6f48a92f4b331514ea688909015"),
            "Third withdrawal not finalized"
        );
        assertTrue(
            l1Gateway.finalizedWithdrawals(hex"9a8dbccb6171dc54bfcff6471f4194716688619305b6ededc54108ec35b39b09"),
            "Fourth withdrawal not finalized"
        );
    }
}
